//============================================================================
// crt0.S - C 运行时启动与陷阱入口
//============================================================================
    .section .text.init
    .globl _start

_start:
    la      sp, _stack_top

    # A3 插桩：证明 crt0 已执行（DBG_TX，不依赖 DDR）。仅 A3_DDR_DATA 构建生效。
#ifdef A3_DDR_DATA
    li      t0, 0xF0000010
    li      t1, 0x53
    sw      t1, 0(t0)          # 'S'
#endif

    # 清零 .bss
    la      t0, __bss_start
    la      t1, __bss_end
1:
    bgeu    t0, t1, 2f
    sw      x0, 0(t0)
    addi    t0, t0, 4
    j       1b
2:

    # 陷阱向量
    la      t0, trap_entry
    csrw    mtvec, t0

    call    main

    # main 正常返回视为通过
    li      a0, 0
    call    soc_exit
3:
    j       3b

#----------------------------------------------------------------------
# 陷阱入口：保存 caller-saved 寄存器，交给 C 处理，恢复后 mret
#----------------------------------------------------------------------
    .align 4
    .globl trap_entry
    .weak trap_entry          // kernel provides a strong full-context version
trap_entry:
    addi    sp, sp, -64
    sw      ra, 0(sp)
    sw      t0, 4(sp)
    sw      t1, 8(sp)
    sw      t2, 12(sp)
    sw      t3, 16(sp)
    sw      t4, 20(sp)
    sw      t5, 24(sp)
    sw      t6, 28(sp)
    sw      a0, 32(sp)
    sw      a1, 36(sp)
    sw      a2, 40(sp)
    sw      a3, 44(sp)
    sw      a4, 48(sp)
    sw      a5, 52(sp)
    sw      a6, 56(sp)
    sw      a7, 60(sp)

    csrr    a0, mcause
    csrr    a1, mepc
    call    trap_handler_c
    csrw    mepc, a0

    lw      ra, 0(sp)
    lw      t0, 4(sp)
    lw      t1, 8(sp)
    lw      t2, 12(sp)
    lw      t3, 16(sp)
    lw      t4, 20(sp)
    lw      t5, 24(sp)
    lw      t6, 28(sp)
    lw      a0, 32(sp)
    lw      a1, 36(sp)
    lw      a2, 40(sp)
    lw      a3, 44(sp)
    lw      a4, 48(sp)
    lw      a5, 52(sp)
    lw      a6, 56(sp)
    lw      a7, 60(sp)
    addi    sp, sp, 64
    mret
