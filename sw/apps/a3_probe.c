// a3_probe.c - A3 DDR 通路诊断固件
// 目的：在 FSBL 完成 DDR 校准 + post_config + 就绪魔数之后，才发起第一次
//       DDR 访问（6 秒延时），从而区分“早访问把 AXI 主口卡死”与
//       “HP0 读通路本身不通”。所有输出只走 PL UART。
#include "soc.h"

static void delay_sec(uint32_t s)
{
    uint32_t t0 = CLINT_MTIME_LO;
    uint32_t span = s * 50000000u;   /* mtime = 50 MHz */
    while ((uint32_t)(CLINT_MTIME_LO - t0) < span)
        ;
}

int main(void)
{
    printf("P:BOOT\r\n");
    delay_sec(6);
    printf("P:DELAYED\r\n");

    for (int i = 0; i < 5; i++) {
        uint32_t v = *(volatile uint32_t *)0x400000F0u;
        printf("P:MAGIC[%d]=%08x\r\n", i, v);
        delay_sec(1);
    }

    printf("P:T0=%08x T1=%08x T2=%08x\r\n",
           *(volatile uint32_t *)0x40000000u,
           *(volatile uint32_t *)0x40000010u,
           *(volatile uint32_t *)0x40000020u);

    *(volatile uint32_t *)0x40002000u = 0xA5A5A5A5u;
    printf("P:WR=%08x RD=%08x\r\n", 0xA5A5A5A5u,
           *(volatile uint32_t *)0x40002000u);

    printf("P:DONE\r\n");
    for (;;)
        ;
}
