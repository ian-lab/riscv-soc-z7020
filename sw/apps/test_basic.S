#=============================================================================
# test_basic.S - RV32IM 定向自检测试
#
# 约定：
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
    # 1. addi / add / sub
    #------------------------------------------------------------------
    li      x28, 1
    addi    t0, x0, 5
    addi    t0, t0, 7
    li      t1, 12
    bne     t0, t1, fail

    li      t0, 100
    li      t1, 58
    sub     t0, t0, t1
    li      t1, 42
    bne     t0, t1, fail

    #------------------------------------------------------------------
    # 2. 逻辑运算
    #------------------------------------------------------------------
    li      x28, 2
    li      t0, 0x0F0F0F0F
    li      t1, 0x00FF00FF
    and     t2, t0, t1
    li      t3, 0x000F000F
    bne     t2, t3, fail

    or      t2, t0, t1
    li      t3, 0x0FFF0FFF
    bne     t2, t3, fail

    xor     t2, t0, t1
    li      t3, 0x0FF00FF0
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 3. 移位
    #------------------------------------------------------------------
    li      x28, 3
    li      t0, 1
    slli    t0, t0, 20
    li      t1, 0x00100000
    bne     t0, t1, fail

    li      t0, 0x80000000
    srli    t0, t0, 4
    li      t1, 0x08000000
    bne     t0, t1, fail

    li      t0, 0x80000000
    srai    t0, t0, 4
    li      t1, 0xF8000000
    bne     t0, t1, fail

    #------------------------------------------------------------------
    # 4. slt / sltu
    #------------------------------------------------------------------
    li      x28, 4
    li      t0, -1
    li      t1, 1
    slt     t2, t0, t1
    li      t3, 1
    bne     t2, t3, fail

    sltu    t2, t0, t1
    bne     t2, x0, fail
    sltu    t2, t1, t0
    li      t3, 1
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 5. lui / auipc
    #------------------------------------------------------------------
    li      x28, 5
    lui     t0, 0x12345
    li      t1, 0x12345000
    bne     t0, t1, fail

    auipc   t0, 0
5:  auipc   t0, 0
    la      t1, 5b
    bne     t0, t1, fail
    #------------------------------------------------------------------
    # 6. 分支
    #------------------------------------------------------------------
    li      x28, 6
    li      t0, 7
    li      t1, 7
    bne     t0, t1, fail
    beq     t0, t1, 6f
    j       fail
6:

    li      t0, -5
    li      t1, 3
    blt     t0, t1, 7f
    j       fail
7:
    bge     t1, t0, 8f
    j       fail
8:
    bltu    t1, t0, 9f
    j       fail
9:
    li      t0, 0
    li      t1, 0
    bgeu    t0, t1, 10f
    j       fail
10:

    #------------------------------------------------------------------
    # 7. jal / jalr
    #------------------------------------------------------------------
    li      x28, 7
    jal     t0, 11f
    j       fail
11:
    # t0 = 返回地址（jal 后一条指令地址），应 4 字节对齐且非零
    andi    t1, t0, 3
    bne     t1, x0, fail
    beqz    t0, fail

    la      t0, 12f
    jalr    t1, 0(t0)
    j       fail
12:

    #------------------------------------------------------------------
    # 8. 访存
    #------------------------------------------------------------------
    li      x28, 8
    la      t0, scratch
    li      t1, 0x12345678
    sw      t1, 0(t0)
    lw      t2, 0(t0)
    bne     t1, t2, fail

    li      t1, 0xAB
    sb      t1, 8(t0)
    lb      t2, 8(t0)
    li      t3, -85
    bne     t2, t3, fail

    lbu     t2, 8(t0)
    li      t3, 171
    bne     t2, t3, fail

    li      t1, 0x8001
    sh      t1, 12(t0)
    lh      t2, 12(t0)
    li      t3, -32767
    bne     t2, t3, fail

    lhu     t2, 12(t0)
    li      t3, 32769
    bne     t2, t3, fail

    # 字节寻址偏移：sw 后按字节读回
    li      t1, 0x11223344
    sw      t1, 16(t0)
    lbu     t2, 19(t0)
    li      t3, 0x11
    bne     t2, t3, fail
    lbu     t2, 16(t0)
    li      t3, 0x44
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 9. M 扩展：乘法
    #------------------------------------------------------------------
    li      x28, 9
    li      t0, 7
    li      t1, 9
    mul     t2, t0, t1
    li      t3, 63
    bne     t2, t3, fail

    li      t0, 0x80000000
    li      t1, 2
    mulh    t2, t0, t1
    li      t3, 0xFFFFFFFF
    bne     t2, t3, fail

    li      t0, 0x40000000
    li      t1, 4
    mulhu   t2, t0, t1
    li      t3, 1
    bne     t2, t3, fail

    li      t0, -1
    li      t1, 4
    mulhsu  t2, t0, t1
    li      t3, 0xFFFFFFFF
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 10. M 扩展：除法
    #------------------------------------------------------------------
    li      x28, 10
    li      t0, -7
    li      t1, 2
    div     t2, t0, t1
    li      t3, -3
    bne     t2, t3, fail

    rem     t2, t0, t1
    li      t3, -1
    bne     t2, t3, fail

    li      t0, -1
    li      t1, 2
    divu    t2, t0, t1
    li      t3, 0x7FFFFFFF
    bne     t2, t3, fail

    li      t0, 100
    li      t1, 7
    remu    t2, t0, t1
    li      t3, 2
    bne     t2, t3, fail

    # 除零
    li      t0, 5
    li      t1, 0
    div     t2, t0, t1
    li      t3, -1
    bne     t2, t3, fail

    divu    t2, t0, t1
    li      t3, -1
    bne     t2, t3, fail

    rem     t2, t0, t1
    li      t3, 5
    bne     t2, t3, fail

    # 有符号溢出
    li      t0, 0x80000000
    li      t1, -1
    div     t2, t0, t1
    li      t3, 0x80000000
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 11. CSR
    #------------------------------------------------------------------
    li      x28, 11
    li      t0, 0x00000ABC
    csrw    mscratch, t0
    csrr    t1, mscratch
    bne     t0, t1, fail

    li      t1, 0x00000DEF
    csrrw   t2, mscratch, t1
    bne     t2, t0, fail
    csrr    t3, mscratch
    bne     t3, t1, fail

    # csrrs 置位
    li      t0, 0x00000001
    csrrs   x0, mscratch, t0
    csrr    t2, mscratch
    li      t3, 0x00000DEF
    bne     t2, t3, fail

    li      t0, 0x0000000F
    csrrs   x0, mscratch, t0
    csrr    t2, mscratch
    li      t3, 0x00000DEF
    bne     t2, t3, fail

    # csrrc 清位
    li      t0, 0x0000000F
    csrrc   x0, mscratch, t0
    csrr    t2, mscratch
    li      t3, 0x00000DE0
    bne     t2, t3, fail

    #------------------------------------------------------------------
    # 12. ecall 异常与 mret
    #------------------------------------------------------------------
    li      x28, 12
    ecall
    csrr    t0, mcause
    li      t1, 11
    bne     t0, t1, fail

    #------------------------------------------------------------------
    # 13. 循环 + 内存累加（综合冒烟）
    #------------------------------------------------------------------
    li      x28, 13
    la      t0, scratch
    li      t1, 0
    li      t2, 0
    li      t3, 10
13:
    add     t1, t1, t2
    addi    t2, t2, 1
    blt     t2, t3, 13b
    sw      t1, 64(t0)        # 0+1+..+9 = 45
    li      t4, 45
    bne     t1, t4, fail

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
