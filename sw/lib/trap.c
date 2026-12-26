//============================================================================
// trap.c - 陷阱分发、CLINT 辅助、退出
//============================================================================
#include "soc.h"

static void (*s_timer_hook)(void) = 0;

static void (*s_irq_hooks[8])(void) = { 0 };

void irq_hook_set(int bit, void (*fn)(void))
{
    if (bit >= 0 && bit < 8)
        s_irq_hooks[bit] = fn;
}

void timer_set_hook(void (*fn)(void))
{
    s_timer_hook = fn;
}

void clint_set_cmp(uint64_t v)
{
    // 先写高 32 位为全 1 解除比较，避免中途误触发
    CLINT_MTIMECMP_HI = 0xFFFFFFFFu;
    CLINT_MTIMECMP_LO = (uint32_t)v;
    CLINT_MTIMECMP_HI = (uint32_t)(v >> 32);
}

uint64_t clint_mtime(void)
{
    uint32_t hi1, lo, hi2;
    do {
        hi1 = CLINT_MTIME_HI;
        lo  = CLINT_MTIME_LO;
        hi2 = CLINT_MTIME_HI;
    } while (hi1 != hi2);
    return ((uint64_t)hi2 << 32) | lo;
}

void soc_exit(int code)
{
    SIM_FAIL_ID   = (uint32_t)code;
    SIM_EXIT_CODE = (code == 0) ? 1u : 0u;
    for (;;)
        ;
}

uint32_t trap_handler_c(uint32_t cause, uint32_t epc)
{
    if (cause & 0x80000000u) {
        uint32_t code = cause & 0x7FFFFFFFu;

        if (code == 7) {                 // 机器定时器中断
            CLINT_MTIMECMP_HI = 0xFFFFFFFFu;   // 先解除，避免重入
            if (s_timer_hook)
                s_timer_hook();
            return epc;                  // 中断：返回被中断的指令
        }

        if (code == 11) {              // 机器外部中断：P9 聚合器单线（docs/P9_IRQ_PLAN.md §6）
            uint32_t act = IRQ_AGG_PENDING & IRQ_AGG_ENABLE;
            int b;
            for (b = 0; b < 8; b++) {
                if (!(act & (1u << b)))
                    continue;
                if (s_irq_hooks[b])
                    s_irq_hooks[b]();
                else
                    IRQ_AGG_ENABLE = IRQ_AGG_ENABLE & ~(1u << b); // 无 hook：屏蔽该源防电平重入风暴
                IRQ_AGG_PENDING = (1u << b);                      // W1C（同拍置位胜出，事件不丢）
            }
            return epc;
        }

        printf("?unexpected irq code=%u\n", code);
        return epc;
    }

    printf("?exception cause=%u epc=%08x\n", cause, epc);
    soc_exit((int)(0xE0u + (cause & 0xFu)));
    return epc + 4;
}
