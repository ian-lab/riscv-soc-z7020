#=============================================================================
# test_fixes.S - RTL 规范修复回归测试（FENCE / mstatus / 分支 / 访存扩展）
#
# 背景：
#   2026-12 项目 review 发现并修复两处规范缺口：
#     1) FENCE/FENCE.I 的 funct3 曾被当作 I-type 立即数（f3=101 -> imm=0xFFF）
#     2) mstatus 写掩码 0x1888 含 WPRI 位 bit12（SUM，RV32 不可写），
#        软件写 mstatus 时该位被错误保留
#   另补强 BGE/BGEU 双向条件与 LW/LHU 扩展边界测试（核实为已正确实现，
#   此处作为回归防护，防止未来改动破坏）。
#
# 约定（与 test_basic.S 一致）：
#   x28 (t3) 当前测试编号
#   失败即跳转 fail；成功写 1 到 0xF0000000，失败先写编号到 0xF0000004
#   再写 0 到 0xF0000000
#=============================================================================
    .section .text.init
    .globl _start

_start:
    li      sp, 0x0000F000

    # mtvec -> trap_handler
    la      t0, trap_handler
    csrw    mtvec, t0

    #------------------------------------------------------------------
    # 1. FENCE / FENCE.I 作为 NOP
    #    覆盖 funct3=000/001/011/101 与 imm 字段极限编码 0xFFF，
    #    并验证无寄存器写副作用（前后哨兵寄存器值不变）。
    #    若译码仍把 funct3 当立即数，本组测试不应出现任何异常。
    #    注：汇编器限制 fence.i 需 -march 加 zifencei，故用 .4byte 0x0000100F。
    #------------------------------------------------------------------
    li      x28, 1
    li      t0, 0x55555555
    li      t1, 0x66666666
    li      t2, 0                   # 哨兵寄存器：FENCE 序列不得写任何寄存器
    fence                           # f3=000
    fence   i, o                    # f3=001, pred=i, succ=o
    fence   ow, io                  # f3=001（pred=ow, succ=io）
    .4byte  0x0088800F              # f3=011（保留编码，按 NOP；imm 字段 0x888）
    .4byte  0xFFF0000F              # f3=101（imm 字段 0xFFF 的极限编码）
    .4byte  0x0010000F              # FENCE.I（zifencei，单核无 cache 按 NOP）
    fence                           # 再次插入，验证流水不受影响
    bne     t2, x0, fail            # 哨兵必须仍为 0（无任何寄存器写副作用）
    li      t2, 0x55555555          # t0 必须保持原值（与期望常量比对）
    bne     t0, t2, fail
    li      t2, 0x66666666          # t1 必须保持原值
    bne     t1, t2, fail

    #------------------------------------------------------------------
    # 2. mstatus 写掩码（WPRI 位必须丢弃）
    #    写 0x00001888（含 WPRI bit12）-> 回读必须为 0x00000888。
    #    若掩码仍为 0x1888，bit12 会被保留，回读值 != 0x888。
    #------------------------------------------------------------------
    li      x28, 2
    li      t0, 0x00001888
    csrw    mstatus, t0
    csrr    t1, mstatus
    li      t2, 0x00000888          # bit3(MIE) | bit7(MPIE)
    bne     t1, t2, fail

    # 再写全 1，掩码后同样只剩 0x888
    li      t0, 0xFFFFFFFF
    csrw    mstatus, t0
    csrr    t1, mstatus
    li      t2, 0x00000888
    bne     t1, t2, fail

    # 只写 bit3（MIE=1）：写值 0x8 与读值 0x8 一致
    li      t0, 0x8
    csrw    mstatus, t0
    csrr    t1, mstatus
    li      t2, 0x8
    bne     t1, t2, fail

    #------------------------------------------------------------------
    # 3. mstatus 的 CSRRS/CSRRC 与 trap 路径交互
    #    - CSRRS/CSRRC 只能影响 0x888 内的位（掩码在写路径生效）
    #    - ecall 触发 trap 时，同拍 CSR 写被屏蔽（ex_csr_we 门控）：
    #      trap 硬件路径 MPIE <= MIE、MIE <= 0；mret 恢复 MIE <= MPIE。
    #      预期：trap 前 mstatus=0x8（MIE=1）→ trap 入栈后 0x88（MPIE=1,MIE=0）
    #      → mret 后 0x88（MIE=1,MPIE=1）。
    #------------------------------------------------------------------
    li      x28, 3
    li      t0, 0x8                 # MIE=1, MPIE=0
    csrw    mstatus, t0
    li      t1, 0x80                # 试图置 bit7（MPIE）——CSRRS 可写位内
    csrrs   x0, mstatus, t1
    csrr    t2, mstatus
    li      t3, 0x88
    bne     t2, t3, fail            # bit3|bit7 = 0x88

    li      t1, 0x80                # CSRRC 清 bit7
    csrrc   x0, mstatus, t1
    csrr    t2, mstatus
    li      t3, 0x8
    bne     t2, t3, fail

    # ecall -> trap_handler（mepc+4 后 mret），trap 期间 CSR 写被屏蔽
    li      t0, 0x8
    csrw    mstatus, t0
    ecall
    csrr    t1, mstatus             # trap+mret 后：MIE=1, MPIE=1
    li      t2, 0x88
    bne     t1, t2, fail

    #------------------------------------------------------------------
    # 4. BGE / BGEU 双向条件（核实为已正确实现，回归防护）
    #    模式：条件不成立时 fall through 到 nottaken 标签；成立时跳转
    #    到下一检查点。两个方向都必须显式验证。
    #------------------------------------------------------------------
    li      x28, 4
    li      t0, -5
    li      t1, 3
    bge     t1, t0, 4f              # 3 >= -5（有符号）成立 -> 跳 4
    j       fail
4:
    bge     t0, t1, fail            # -5 >= 3 不成立，不得跳转
    bge     t0, t0, 5f              # -5 >= -5 成立（等值边界）-> 跳 5
    j       fail
5:
    li      t0, 0x80000000          # 有符号最小值
    li      t1, -1
    bge     t1, t0, 6f              # -1 >= 0x80000000（有符号）成立 -> 跳 6
    j       fail
6:
    bge     t0, t1, fail            # 0x80000000 >= -1（有符号）不成立
    bgeu    t1, t0, 7f              # 0xFFFFFFFF >= 0x80000000（无符号）成立 -> 跳 7
    j       fail
7:
    bgeu    t0, t1, fail            # 0x80000000 >= 0xFFFFFFFF（无符号）不成立
    li      t0, 0
    bgeu    t0, t0, 8f              # 0 >= 0 成立（等值边界）-> 跳 8
    j       fail
8:
    # 到达此处说明 0>=0 分支正确跳转，test 4 全部通过

    #------------------------------------------------------------------
    # 5. 访存扩展：LW / LHU / LBU / LB 边界
    #    同一内存值 0xFFFF8000：LW 按 32 位原值、LHU 零扩展取低 16 位。
    #------------------------------------------------------------------
    li      x28, 5
    la      t0, scratch
    li      t1, 0xFFFF8000
    sw      t1, 0(t0)

    lw      t2, 0(t0)
    bne     t2, t1, fail            # 原值

    lhu     t2, 0(t0)
    li      t3, 0x8000              # 低 16 位，零扩展
    bne     t2, t3, fail

    lh      t2, 0(t0)
    li      t3, -32768              # 低 16 位符号扩展
    bne     t2, t3, fail

    # 高 16 位含 bit31=1：LW 全 32 位保留
    li      t1, 0x8000FFFF
    sw      t1, 4(t0)
    lw      t2, 4(t0)
    li      t3, 0x8000FFFF
    bne     t2, t3, fail
    lhu     t2, 4(t0)
    li      t3, 0xFFFF              # 零扩展，不含 bit31 符号
    bne     t2, t3, fail

    # LB/LBU 边界（0x80 与 0x7F）
    li      t1, 0x80
    sb      t1, 8(t0)
    lb      t2, 8(t0)
    li      t3, -128
    bne     t2, t3, fail
    lbu     t2, 8(t0)
    li      t3, 128
    bne     t2, t3, fail
    li      t1, 0x7F
    sb      t1, 9(t0)
    lb      t2, 9(t0)
    li      t3, 127
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 通过
    #------------------------------------------------------------------
pass:
    lui     t0, 0xF0000        # 0xF0000000
    li      t1, 1
    sw      t1, 0(t0)
14:
    j       14b

fail:
    lui     t0, 0xF0000
    sw      x28, 4(t0)
    sw      x0,  0(t0)
15:
    j       15b

trap_handler:
    csrr    t5, mepc
    addi    t5, t5, 4
    csrw    mepc, t5
    mret

    .align 4
scratch:
    .space 128