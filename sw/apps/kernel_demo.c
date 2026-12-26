//============================================================================
// kernel_demo.c - 最小抢占式内核演示（稳定版）
//
//   4 个任务并发运行，由 CLINT mtime 每 1 ms 触发抢占调度。
//   监视器在 3 tick 后通过退出口上报 (ticks<<16 | switches) 并结束仿真。
//   仿真命令：bash scripts/run_sim.sh soc APP=kernel_demo
//
//   注：shell_task 为实验性功能（轮询 UART 会与 CLINT 的 AXI 写竞争，
//   在当前 SoC 上可能导致 tick 停滞）。稳定版默认不启用 shell。
//============================================================================
#include "soc.h"
#include "kernel.h"

static void task_a(uint32_t arg)
{
    (void)arg;
    for (;;) {
        GPIO_LED = (GPIO_LED ^ 0x1u) & 0xFu;   // 翻转 LED0
        kernel_delay(2);
    }
}

static void task_b(uint32_t arg)
{
    (void)arg;
    for (;;) {
        GPIO_LED = (GPIO_LED ^ 0x2u) & 0xFu;   // 翻转 LED1
        kernel_delay(3);
    }
}

static void task_c(uint32_t arg)
{
    (void)arg;
    for (;;)
        kernel_delay(5);
}

static void task_monitor(uint32_t arg)
{
    uint32_t prev = 0;
    (void)arg;
    for (;;) {
        uint32_t t = kernel_ticks();
        if (t != prev) {
            GPIO_LED = (GPIO_LED + 1u) & 0xFu;
            prev = t;
        }
        if (t >= 3) {
            // 编码到退出口：高 16 位 ticks，低 16 位 switches
            SIM_FAIL_ID = (kernel_ticks() << 16) | (kernel_switches() & 0xFFFFu);
            soc_exit(0);
        }
        kernel_delay(1);
    }
}

int main(void)
{
    kernel_init();
    kernel_add_task(task_a,       0);
    kernel_add_task(task_b,       0);
    kernel_add_task(task_c,       0);
    kernel_add_task(task_monitor, 0);
    kernel_start();
    return 0;
}
