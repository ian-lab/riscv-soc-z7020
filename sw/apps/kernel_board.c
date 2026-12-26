//============================================================================
// kernel_board.c - 最小抢占式内核（板卡永久运行版）
//
//   4 个任务并发，由 CLINT mtime 每 1 ms 触发抢占调度。
//   与 kernel_demo 的区别：不调用 soc_exit（仿真专用退出口），永久运行。
//   monitor 在启动阶段前 40 tick 每 tick 打印一次（用于确认 tick 持续推进），
//   之后转为每 200 tick（200 ms）打印一次调度统计和各任务计数。
//   不使用 shell：高频 UART 轮询会与 CLINT 的 AXI 写竞争，导致 tick 停滞。
//
//   仿真：bash scripts/run_sim.sh soc APP=kernel_board
//   板卡：fpga/scripts/vivado_impl.sh kernel_board 后烧写 riscv_soc.bit
//============================================================================
#include "soc.h"
#include "kernel.h"

static volatile uint32_t g_cnt_a = 0;
static volatile uint32_t g_cnt_b = 0;
static volatile uint32_t g_cnt_c = 0;

static void task_a(uint32_t arg)
{
    (void)arg;
    for (;;) {
        g_cnt_a++;
        GPIO_LED = (GPIO_LED ^ 0x1u) & 0xFu;   // 翻转 LED0
        kernel_delay(2);
    }
}

static void task_b(uint32_t arg)
{
    (void)arg;
    for (;;) {
        g_cnt_b++;
        GPIO_LED = (GPIO_LED ^ 0x2u) & 0xFu;   // 翻转 LED1
        kernel_delay(3);
    }
}

static void task_c(uint32_t arg)
{
    (void)arg;
    for (;;) {
        g_cnt_c++;
        GPIO_LED = (GPIO_LED ^ 0x4u) & 0xFu;   // 翻转 LED2
        kernel_delay(5);
    }
}

static void task_monitor(uint32_t arg)
{
    uint32_t last = 0;
    uint32_t boot = 0;
    (void)arg;
    for (;;) {
        uint32_t t = kernel_ticks();
        // 启动阶段前 40 tick 每 tick 打印一次，确认 tick 是否持续推进；
        // 之后转为每 200 tick 打印一次。
        if (boot < 40u && t >= boot) {
            printf("\r\n[KERNEL] tick=%u sw=%u cur=%u | a=%u b=%u c=%u",
                   t, kernel_switches(), kernel_current_id(),
                   g_cnt_a, g_cnt_b, g_cnt_c);
            boot = t + 1u;
            last = t;
        } else if ((uint32_t)(t - last) >= 200u) {
            last = t;
            printf("\r\n[KERNEL] tick=%u sw=%u cur=%u | a=%u b=%u c=%u",
                   t, kernel_switches(), kernel_current_id(),
                   g_cnt_a, g_cnt_b, g_cnt_c);
        }
        kernel_delay(1);
    }
}

int main(void)
{
    printf("\r\n=== MINI KERNEL BOARD RUN ===\r\n");
    printf("4 tasks / CLINT 1ms tick / 50MHz\r\n");

    kernel_init();
    kernel_add_task(task_a,      0);
    kernel_add_task(task_b,      0);
    kernel_add_task(task_c,      0);
    kernel_add_task(task_monitor, 0);
    printf("[boot] 4 tasks added, starting scheduler\r\n");
    kernel_start();

    for (;;) ;   // kernel_start 通过 mret 进入首个任务，不会返回
    return 0;
}
