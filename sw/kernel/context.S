//============================================================================
// context.S - 完整上下文陷阱入口与任务切换
//
// 设计要点：
//   mscratch 保存当前 tcb_t*（tcb.sp 位于偏移 0）
//   陷阱入口把当前任务全部 32 个通用寄存器 + mepc + mstatus 存入自身栈
//   C 调度器返回新的 tcb_t*（0 表示保持当前任务）
//   出口从新任务栈恢复上下文，mret 返回
//
// 与 crt0.S 的关系：crt0.S 的 trap_entry 已改为 weak，本文件为 strong 实现。
//============================================================================
    .section .text
    .align 4
    .globl trap_entry
trap_entry:
    # 当前 sp 指向被中断任务的栈；先预留 144 字节上下文帧
    addi    sp, sp, -144

    # 保存 x1, x3..x31（x0 恒零，x2=sp 已由栈顶隐含保存）
    sw      ra,   0(sp)        # x1
    sw      gp,   4(sp)        # x3
    sw      tp,   8(sp)        # x4
    sw      t0,  12(sp)        # x5
    sw      t1,  16(sp)        # x6
    sw      t2,  20(sp)        # x7
    sw      s0,  24(sp)        # x8
    sw      s1,  28(sp)        # x9
    sw      a0,  32(sp)        # x10
    sw      a1,  36(sp)        # x11
    sw      a2,  40(sp)        # x12
    sw      a3,  44(sp)        # x13
    sw      a4,  48(sp)        # x14
    sw      a5,  52(sp)        # x15
    sw      a6,  56(sp)        # x16
    sw      a7,  60(sp)        # x17
    sw      s2,  64(sp)        # x18
    sw      s3,  68(sp)        # x19
    sw      s4,  72(sp)        # x20
    sw      s5,  76(sp)        # x21
    sw      s6,  80(sp)        # x22
    sw      s7,  84(sp)        # x23
    sw      s8,  88(sp)        # x24
    sw      s9,  92(sp)        # x25
    sw      s10, 96(sp)        # x26
    sw      s11,100(sp)        # x27
    sw      t3, 104(sp)        # x28
    sw      t4, 108(sp)        # x29
    sw      t5, 112(sp)        # x30
    sw      t6, 116(sp)        # x31

    # 保存陷.Control/Status：注意 trap 时硬件已把 MIE 清零，
    # 因此这里保存的 mstatus 是「关中断」状态，恢复后由 mret 按 MPIE 打开。
    csrr    t0, mepc
    sw      t0, 124(sp)
    csrr    t0, mstatus
    sw      t0, 128(sp)

    # 更新当前任务栈顶：mscratch -> tcb_t*，tcb.sp 在偏移 0
    csrr    t1, mscratch
    sw      sp, 0(t1)

    # 调用 C 调度器：uint32_t kernel_trap_c(cause, epc, sp)
    # 返回新的 tcb_t*（0 = 保持当前任务）
    csrr    a0, mcause
    csrr    a1, mepc
    mv      a2, sp
    call    kernel_trap_c

    # 若调度器返回 0，保持当前任务；否则切换 mscratch 与 sp
    beqz    a0, .Lrestore
    csrw    mscratch, a0
    lw      sp, 0(a0)          # 新任务的栈顶（上下文帧基址）

.Lrestore:
    lw      ra,   0(sp)
    lw      gp,   4(sp)
    lw      tp,   8(sp)
    lw      t0,  12(sp)
    lw      t1,  16(sp)
    lw      t2,  20(sp)
    lw      s0,  24(sp)
    lw      s1,  28(sp)
    lw      a0,  32(sp)
    lw      a1,  36(sp)
    lw      a2,  40(sp)
    lw      a3,  44(sp)
    lw      a4,  48(sp)
    lw      a5,  52(sp)
    lw      a6,  56(sp)
    lw      a7,  60(sp)
    lw      s2,  64(sp)
    lw      s3,  68(sp)
    lw      s4,  72(sp)
    lw      s5,  76(sp)
    lw      s6,  80(sp)
    lw      s7,  84(sp)
    lw      s8,  88(sp)
    lw      s9,  92(sp)
    lw      s10, 96(sp)
    lw      s11,100(sp)
    lw      t3, 104(sp)
    lw      t4, 108(sp)
    lw      t5, 112(sp)
    lw      t6, 116(sp)
    lw      t0, 124(sp)
    csrw    mepc, t0
    lw      t0, 128(sp)
    csrw    mstatus, t0
    addi    sp, sp, 144
    mret

//---------------------------------------------------------------------------
// kernel_start_first(tcb_t *t): 从内核启动第一个任务
//   由 C 调用，a0 = tcb_t*；构造好的帧已在 t->sp 中
//---------------------------------------------------------------------------
    .align 4
    .globl kernel_start_first
kernel_start_first:
    csrw    mscratch, a0
    lw      sp, 0(a0)
    j       .Lrestore
