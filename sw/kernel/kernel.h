//============================================================================
// kernel.h - 最小抢占式内核对外接口
//   RV32IM / CLINT mtime / 64KB BRAM
//============================================================================
#ifndef KERNEL_H
#define KERNEL_H

#include <stdint.h>

// 注意：不要用 irq_disable/irq_enable 包裹长打印。
// 本内核在 trap 时保存/恢复 mstatus，若在关中断窗口内发生 tick，
// 恢复后 MIE 会被上下文帧的关中断值覆盖，导致中断永久关闭。
// 多任务输出允许偶发交错。

#define KERNEL_MAX_TASKS   4
#define KERNEL_STACK_SIZE  2048          // 字节，每任务独立栈
#define KERNEL_TICK_HZ     1000          // 1 ms 时间片
#define KERNEL_CPU_HZ      50000000u     // 50 MHz
#define KERNEL_TICK_CYCLES (KERNEL_CPU_HZ / KERNEL_TICK_HZ)

// ---------------------------------------------------------------------------
// 上下文帧偏移（必须与 context.S 完全一致）
// 保存 x1,x3..x31 共 31 个寄存器 + mepc + mstatus，帧大小 144 字节（16 对齐）
// ---------------------------------------------------------------------------
#define CTX_RA       0
#define CTX_GP       4
#define CTX_TP       8
#define CTX_T0      12
#define CTX_T1      16
#define CTX_T2      20
#define CTX_S0      24
#define CTX_S1      28
#define CTX_A0      32
#define CTX_A1      36
#define CTX_A2      40
#define CTX_A3      44
#define CTX_A4      48
#define CTX_A5      52
#define CTX_A6      56
#define CTX_A7      60
#define CTX_S2      64
#define CTX_S3      68
#define CTX_S4      72
#define CTX_S5      76
#define CTX_S6      80
#define CTX_S7      84
#define CTX_S8      88
#define CTX_S9      92
#define CTX_S10     96
#define CTX_S11    100
#define CTX_T3     104
#define CTX_T4     108
#define CTX_T5     112
#define CTX_T6     116
#define CTX_MEPC   124
#define CTX_MSTATUS 128
#define CTX_SIZE   144

// 任务控制块。sp 必须是第一个成员：汇编入口通过 mscratch 指向它。
typedef struct {
    uint32_t   sp;                        // +0x00  当前栈顶（保存上下文时更新）
    volatile uint32_t delay_ticks;        // +0x04  剩余延时（tick 数）
    volatile uint8_t  state;              // +0x08  0=空 1=就绪 2=延时
    volatile uint8_t  yield_requested;    // +0x09  主动让出标志
    uint8_t    _pad[2];
    uint32_t   reserved;                  // +0x0C  保持 16 字节对齐
    uint32_t   stack[KERNEL_STACK_SIZE / 4];
} __attribute__((aligned(16))) tcb_t;

// 重要：state / delay_ticks / yield_requested 被 tick 中断异步修改，
// 在 kernel_delay / kernel_yield 的等待循环中被读取。必须声明为 volatile，
// 否则 -O2 会把 "state=2; while(state==2);" 优化成 while(1) 死循环
// （反汇编为 "j self"），任务永久卡死、tick 不再推进。

typedef void (*task_fn_t)(uint32_t arg);

// 内核生命周期
void     kernel_init(void);
void     kernel_add_task(task_fn_t fn, uint32_t arg);
void     kernel_start(void);

// 调度器 / 时钟
void     kernel_tick(void);              // 由 trap 层调用
void     kernel_yield(void);             // 主动让出 CPU
void     kernel_delay(uint32_t ms);      // 延时（可被抢占）

// 运行统计（供 shell 查询）
uint32_t kernel_ticks(void);
uint32_t kernel_switches(void);
uint32_t kernel_current_id(void);

// 命令行 shell（在独立任务中运行）
void     shell_task(uint32_t arg);

#endif // KERNEL_H
