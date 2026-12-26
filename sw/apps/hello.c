//============================================================================
// hello.c - C 运行时自检：printf / GPIO / 定时器中断
//============================================================================
#include "soc.h"

static volatile int timer_fired = 0;

static void on_timer(void)
{
    timer_fired = 1;
}

static void check(int cond, int id)
{
    if (!cond) {
        printf("FAIL @ case %d\n", id);
        soc_exit(id);
    }
}

int main(void)
{
    printf("\n=== RISC-V SoC on MicroZus-20 ===\n");
    printf("build: %s %s\n", __DATE__, __TIME__);

    // ---- GPIO ----
    GPIO_LED = 0x5;
    check((GPIO_LED & 0xF) == 0x5, 1);

    // 按键：仿真里 TB 灌 0xA；真板无按键时上拉读到 0xF。两者都接受。
    uint32_t key = GPIO_KEY & 0xFu;
    check(key == 0xA || key == 0xF, 2);
    printf("gpio: led=%x key=%x\n", GPIO_LED & 0xF, key);

    // ---- printf 数值格式 ----
    printf("fmt : d=%d u=%u x=%08x X=%02X c=%c s=%s\n",
           -12345, 4000000000u, 0xDEADBEEFu, 0x7u, 'R', "riscv");

    // ---- 定时器中断 ----
    timer_set_hook(on_timer);
    mie_write(0x80);                            // MTIE
    uint64_t t0 = clint_mtime();
    clint_set_cmp(t0 + 5000);
    irq_enable();

    while (!timer_fired)
        ;

    irq_disable();
    uint64_t t1 = clint_mtime();
    check(timer_fired == 1, 3);
    printf("timer: fired after %u cycles\n", (uint32_t)(t1 - t0));

    // ---- 中断后再用 UART，确认上下文完好 ----
    printf("post-irq: led=%x\n", GPIO_LED & 0xF);

    GPIO_LED = 0xA;
    check((GPIO_LED & 0xF) == 0xA, 4);

    printf("ALL PASS\n");
    return 0;
}
