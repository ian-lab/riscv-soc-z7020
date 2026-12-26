//============================================================================
// kernel.c - 最小抢占式内核：轮转调度 + 延时 + 统计
//============================================================================
#include "soc.h"
#include "kernel.h"

extern void kernel_start_first(tcb_t *t);

static tcb_t        g_tasks[KERNEL_MAX_TASKS];
static tcb_t *volatile g_current = 0;
static uint32_t     g_count   = 0;
static volatile uint32_t g_ticks    = 0;
static volatile uint32_t g_switches = 0;

static inline void mscratch_write(tcb_t *t)
{
    __asm__ volatile ("csrw mscratch, %0" :: "r"(t));
}

//---------------------------------------------------------------------------
// 初始化
//---------------------------------------------------------------------------
void kernel_init(void)
{
    for (uint32_t i = 0; i < KERNEL_MAX_TASKS; i++) {
        g_tasks[i].state = 0;
        g_tasks[i].delay_ticks = 0;
        g_tasks[i].yield_requested = 0;
    }
    g_count = 0;
    g_current = 0;
    g_ticks = 0;
    g_switches = 0;
}

//---------------------------------------------------------------------------
// 添加一个任务。构造初始上下文帧，使其第一次被恢复时直接进入 fn(arg)。
//---------------------------------------------------------------------------
void kernel_add_task(task_fn_t fn, uint32_t arg)
{
    if (g_count >= KERNEL_MAX_TASKS)
        return;

    tcb_t *t = &g_tasks[g_count++];
    t->state = 1;                     // READY
    t->delay_ticks = 0;
    t->yield_requested = 0;

    // 栈顶：stack 数组末尾，向下留出一个 144 字节上下文帧
    uint32_t *top = t->stack + (KERNEL_STACK_SIZE / 4);
    uint32_t *frame = (uint32_t *)((uint32_t)top - CTX_SIZE);
    for (uint32_t i = 0; i < CTX_SIZE / 4; i++)
        frame[i] = 0;

    frame[CTX_A0 / 4]      = arg;                 // a0 = 任务参数
    frame[CTX_RA / 4]      = (uint32_t)0;         // 任务不应返回；返回即异常
    frame[CTX_MEPC / 4]    = (uint32_t)fn;        // mret 后从 fn 开始执行
    frame[CTX_MSTATUS / 4] = 0x00000080u;         // MPIE=1, MIE=0 -> mret 后开中断

    t->sp = (uint32_t)frame;
}

//---------------------------------------------------------------------------
// 轮转选择下一个就绪任务：优先让出标志，其次按编号轮转
//---------------------------------------------------------------------------
static tcb_t *pick_next(tcb_t *cur)
{
    uint32_t cur_idx = cur ? (uint32_t)(cur - g_tasks) : 0;
    if (cur_idx >= g_count)
        cur_idx = 0;

    // 从 cur+1 开始环形扫描所有任务（含 cur），实现公平轮转。
    // 关键是第一轮就包含 cur 之后的所有任务，避免总是选中 task0
    // 导致当前任务无法真正让出 CPU。
    for (uint32_t k = 1; k <= g_count; k++) {
        uint32_t i = (cur_idx + k) % g_count;
        tcb_t *t = &g_tasks[i];
        if (t->state == 1)
            return t;
    }

    // 无就绪任务：退回当前任务（延时中的任务继续占用直到 tick 唤醒）
    return cur;
}

//---------------------------------------------------------------------------
// 时钟节拍：由陷阱层调用（已在关中断上下文中）
//---------------------------------------------------------------------------
void kernel_tick(void)
{
    g_ticks++;

    // 设定下一次比较值：绝对时间 + 一个 tick 周期
    uint64_t now = clint_mtime();
    clint_set_cmp(now + KERNEL_TICK_CYCLES);

    // 递减延时计数，唤醒到期任务
    for (uint32_t i = 0; i < g_count; i++) {
        tcb_t *t = &g_tasks[i];
        if (t->state == 2 && t->delay_ticks > 0) {
            t->delay_ticks--;
            if (t->delay_ticks == 0)
                t->state = 1;
        }
        t->yield_requested = 0;
    }

    tcb_t *next = pick_next(g_current);
    if (next != g_current)
        g_switches++;
    g_current = next;
}

//---------------------------------------------------------------------------
// 陷阱分发（由 context.S 调用）
// 返回：新的 tcb_t*（0 = 保持当前任务）
//---------------------------------------------------------------------------
uint32_t kernel_trap_c(uint32_t cause, uint32_t epc, uint32_t sp)
{
    (void)sp;

    if (cause & 0x80000000u) {
        uint32_t code = cause & 0x7Fu;
        if (code == 7) {                       // 机器定时器中断
            // 先解除比较，避免 handler 内重入
            CLINT_MTIMECMP_HI = 0xFFFFFFFFu;
            kernel_tick();
            return (uint32_t)g_current;
        }
        printf("[kernel] unexpected irq code=%u\n", code);
        return 0;
    }

    printf("[kernel] exception cause=%u epc=%08x\n", cause, epc);
    soc_exit((int)(0xE0u + (cause & 0x0Fu)));
    return 0;
}

//---------------------------------------------------------------------------
// 启动内核：装载第一个任务上下文，开启定时器中断
//---------------------------------------------------------------------------
void kernel_start(void)
{
    if (g_count == 0)
        return;

    g_current = &g_tasks[0];
    mscratch_write(g_current);

    // 首次比较值
    clint_set_cmp(clint_mtime() + KERNEL_TICK_CYCLES);

    // 开启机器定时器中断，然后进入第一个任务。
    // 关键：kernel_start_first 用 mret 进入任务，硬件执行 MIE <- MPIE。
    // 因此任务初始上下文的 mstatus 必须是 0x80（MPIE=1），
    // 这样 mret 之后 MIE=1，定时器中断才能真正打开。
    // 注意 irq_enable() 只置 MIE，mret 会立刻用 MPIE 覆盖它，不能依赖它。
    mie_write(1u << 7);
    kernel_start_first(g_current);

    // 不会返回
    for (;;)
        ;
}

//---------------------------------------------------------------------------
// 主动让出 / 延时
//---------------------------------------------------------------------------
void kernel_yield(void)
{
    tcb_t *self = g_current;
    if (!self)
        return;
    self->yield_requested = 1;
    // 不主动触发陷阱：等待下一次 tick 清除标志并切走（最大延迟 1 ms）。
    // tick 中统一清除 yield_requested，因此这里读自身 TCB 即可。
    while (self->yield_requested)
        ;
}

void kernel_delay(uint32_t ms)
{
    tcb_t *self = g_current;
    if (!self || ms == 0)
        return;
    self->delay_ticks = ms;
    self->state = 2;
    // 任务被挂起直到 tick 把 state 恢复为 1 并被重新调度；
    // 恢复执行时 g_current 必为 self，故读自身 TCB 的 state 即可。
    while (self->state == 2)
        ;
}

//---------------------------------------------------------------------------
// 统计查询
//---------------------------------------------------------------------------
uint32_t kernel_ticks(void)      { return g_ticks; }
uint32_t kernel_switches(void)   { return g_switches; }
uint32_t kernel_current_id(void)
{
    return g_current ? (uint32_t)(g_current - g_tasks) : 0xFFFFFFFFu;
}
