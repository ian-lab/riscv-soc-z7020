#=============================================================================
# ddr_path_test.S - A2 DDR 数据通路测试（v9：端到端验证版）
#
# 设计要点：
#   1. 启动延时 ~9s：等 PS 侧 FSBL 完成 DDR 校准、ps7_post_config（释放
#      PS-PL AXI 接口复位）与预填，之后 SoC 才开始访问 DDR。
#      （PL 在 fpga -f 时即开始运行，早于 FSBL，故必须等待）
#   2. 测试顺序改为「SoC 自己写 → 自己读回」，避免 PS 侧 L2 脏行造成的
#      伪失败（PS 的 cacheable 写可能尚未落到 DDR）
#   3. 结束后打印插桩计数，便于判读
#
# 判读标记：
#   W20 / R20=<val>   写 0x20 = DEADBEEF 并读回
#   W00 / R00=<val>   写 0x00 = 12345678 并读回
#   S=<stat>          0xF000_0020 插桩寄存器
#   PASS / FAIL
#=============================================================================
    .section .text.init

_start:
    li      sp, 0x0000F000
    la      t0, trap_handler
    csrw    mtvec, t0

    # 等待 PS 侧就绪标志（替代固定延时）
    #   FSBL 完成 DDR 校准 + ps7_post_config + 预填后，把魔数写到
    #   DDR 0x1000_00F0（SoC 侧 0x4000_00F0）。在此之前访问会超时返回，
    #   循环重试即可；标志出现即立刻开跑，无固定等待。
9:  li      t0, 0x400000F0
    lw      t1, 0(t0)
    li      t2, 0x600DCAFE
    bne     t1, t2, 9b

    la      a0, msg_start
    call    puts

    # ---- 写 0x4000_0020 = 0xDEADBEEF，读回 ----
    la      a0, mW20
    call    puts
    li      t0, 0x40000020
    li      t1, 0xDEADBEEF
    sw      t1, 0(t0)
    lw      s2, 0(t0)
    la      a0, mR20
    call    puts
    mv      a0, s2
    call    phex_nl
    li      t2, 0xDEADBEEF
    bne     s2, t2, fail

    # ---- 写 0x4000_0000 = 0x12345678，读回 ----
    la      a0, mW00
    call    puts
    li      t0, 0x40000000
    li      t1, 0x12345678
    sw      t1, 0(t0)
    lw      s2, 0(t0)
    la      a0, mR00
    call    puts
    mv      a0, s2
    call    phex_nl
    li      t2, 0x12345678
    bne     s2, t2, fail

    # ---- 打印插桩寄存器 ----
    la      a0, mS
    call    puts
    li      t0, 0xF0000020
    lw      s2, 0(t0)
    mv      a0, s2
    call    phex_nl

    # ---- 通过：写结果 1 ----
    li      t0, 0x40000030
    li      t1, 1
    sw      t1, 0(t0)
    la      a0, msg_pass
    call    puts
1:  j       1b

fail:
    la      a0, msg_fail
    call    puts
    mv      a0, s2
    call    phex_nl
    li      t0, 0x40000030
    sw      x0, 0(t0)
2:  j       2b

putc:
    li      t0, 0xF0000010
    sw      a0, 0(t0)
    ret

puts:
    addi    sp, sp, -8
    sw      ra, 0(sp)
    mv      s0, a0
puts_loop:
    lb      a1, 0(s0)
    beqz    a1, puts_done
    mv      a0, a1
    call    putc
    addi    s0, s0, 1
    j       puts_loop
puts_done:
    lw      ra, 0(sp)
    addi    sp, sp, 8
    ret

phex:
    addi    sp, sp, -16
    sw      ra, 0(sp)
    sw      s0, 4(sp)
    sw      s1, 8(sp)
    mv      s0, a0
    li      s1, 8
phex_loop:
    srli    a1, s0, 28
    andi    a1, a1, 0xF
    slli    s0, s0, 4
    li      t1, 10
    blt     a1, t1, phex_digit
    addi    a0, a1, 55
    j       phex_emit
phex_digit:
    addi    a0, a1, 48
phex_emit:
    call    putc
    addi    s1, s1, -1
    bnez    s1, phex_loop
    lw      ra, 0(sp)
    lw      s0, 4(sp)
    lw      s1, 8(sp)
    addi    sp, sp, 16
    ret

phex_nl:
    addi    sp, sp, -8
    sw      ra, 0(sp)
    call    phex
    li      a0, 13
    call    putc
    li      a0, 10
    call    putc
    lw      ra, 0(sp)
    addi    sp, sp, 8
    ret

trap_handler:
    li      t6, 0xF0000010
    li      t5, 33
    sw      t5, 0(t6)
    csrr    t5, mepc
    addi    t5, t5, 4
    csrw    mepc, t5
    mret

    .section .rodata
msg_start:
    .asciz  "DDR_PATH_TEST v9 start\r\n"
mW20:
    .asciz  "W20\r\n"
mR20:
    .asciz  "R20="
mW00:
    .asciz  "W00\r\n"
mR00:
    .asciz  "R00="
mS:
    .asciz  "S="
msg_pass:
    .asciz  "DDR_PATH_TEST PASS\r\n"
msg_fail:
    .asciz  "DDR_PATH_TEST FAIL got="
