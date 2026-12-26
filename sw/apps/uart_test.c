//============================================================================
// uart_test.c - PL UART 持续心跳测试（JM1 R19/T19 -> USB-TTL）
//   50 MHz 下每约 1 秒打印一行，便于用串口助手随时观察
//============================================================================
#include "soc.h"

static void delay_cycles(uint32_t n)
{
    uint64_t t0 = clint_mtime();
    while ((uint32_t)(clint_mtime() - t0) < n)
        ;
}

int main(void)
{
    printf("\n\n=== UART HEARTBEAT TEST ===\n");
    printf("board : MicroZus-20  XC7Z020\n");
    printf("build : %s %s\n", __DATE__, __TIME__);
    printf("baud  : 115200 8N1\n");

    uint32_t n = 0;
    for (;;) {
        printf("HB %u  mtime=%u  led=%x\n",
               n++, (uint32_t)clint_mtime(), GPIO_LED & 0xFu);

        // 每 4 行翻转一次 LED，顺便确认程序在跑
        if ((n & 0x3u) == 0)
            GPIO_LED = (GPIO_LED ^ 0x1u) & 0xFu;

        delay_cycles(50000000u);   // 约 1 秒 @ 50 MHz
    }
    return 0;
}
