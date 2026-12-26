//============================================================================
// shell.c - 极简命令行（在独立任务中运行）
//   命令: help / stat / led [0|1] / clear
//   轮询 UART 接收，不依赖外部中断（当前 SoC 无 PLIC）
//
//   注意：本内核的 mstatus 由每次 trap 的上下文帧完整保存/恢复。
//   若在 irq_disable 与 irq_enable 之间发生 tick，恢复时 MIE 会被
//   上下文帧里的关中断值覆盖，导致全局中断永久关闭（死锁）。
//   因此所有打印都不关中断，接受多任务输出偶发交错。
//============================================================================
#include "soc.h"
#include "kernel.h"

#define CMD_BUF  32

static char  s_buf[CMD_BUF];
static int   s_len = 0;

static int local_strncmp(const char *a, const char *b, unsigned n)
{
    while (n--) {
        if (*a != *b) return (int)(unsigned char)*a - (int)(unsigned char)*b;
        if (*a == '\0') return 0;
        a++; b++;
    }
    return 0;
}
#define strncmp local_strncmp

static void cmd_help(void)
{
    printf("\r\n[shell] commands:\r\n");
    printf("  help        show this message\r\n");
    printf("  stat        ticks / switches / current task\r\n");
    printf("  led 0|1     turn LED off / on\r\n");
    printf("  clear       clear screen\r\n");
}

static void cmd_stat(void)
{
    printf("\r\n[shell] stat:\r\n");
    printf("  ticks    = %u\r\n", kernel_ticks());
    printf("  switches = %u\r\n", kernel_switches());
    printf("  current  = task %u\r\n", kernel_current_id());
}

static void run_command(void)
{
    s_buf[s_len] = '\0';

    if (s_len == 0) {
        // 空行
    } else if (strncmp(s_buf, "help", 4) == 0) {
        cmd_help();
    } else if (strncmp(s_buf, "stat", 4) == 0) {
        cmd_stat();
    } else if (strncmp(s_buf, "led", 3) == 0) {
        char c = s_len > 4 ? s_buf[4] : '?';
        if (c == '0') { GPIO_LED = 0x0u; printf("\r\n[shell] LED off\r\n"); }
        else if (c == '1') { GPIO_LED = 0x1u; printf("\r\n[shell] LED on\r\n"); }
        else printf("\r\n[shell] usage: led 0|1\r\n");
    } else if (strncmp(s_buf, "clear", 5) == 0) {
        printf("\r\n\r\n[shell] cleared\r\n");
    } else {
        printf("\r\n[shell] unknown: %s\r\n", s_buf);
    }

    s_len = 0;
    printf("[shell]$ ");
}

void shell_task(uint32_t arg)
{
    (void)arg;
    printf("\r\n=== MINI SHELL READY (type help) ===\r\n");
    printf("[shell]$ ");

    for (;;) {
        // 每次循环先让出一个 tick，保证轮询不会饿死其它任务与时钟节拍。
        // 当前 SoC 无外部中断，UART 只能轮询；主动让出是必须的。
        kernel_delay(1);

        if (UART_STAT & UART_ST_RX_AVAIL) {
            char c = (char)(UART_RX & 0xFFu);
            uart_putc(c);                 // echo

            if (c == '\r' || c == '\n') {
                uart_putc('\r');
                uart_putc('\n');
                run_command();
            } else if (c == '\b' || c == 127) {
                if (s_len > 0) {
                    s_len--;
                    uart_putc('\b');
                    uart_putc(' ');
                    uart_putc('\b');
                }
            } else if (s_len < CMD_BUF - 1) {
                s_buf[s_len++] = c;
            }
        }
    }
}
