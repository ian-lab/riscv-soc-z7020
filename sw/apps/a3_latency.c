// a3_latency.c - PL 侧 DDR(HP0) 访问延迟微基准
// 计时源：CLINT mtime，1 tick = 1 周期 @50 MHz。
// 每个阶段跑 N 次取平均；空循环开销单独测，便于扣除。
#include "soc.h"

#define DDR_BASE 0x40002000u
#define N        2000u

static volatile uint32_t sink;
static uint32_t bram_buf[64];

int main(void)
{
    printf("L:BOOT\r\n");
    while (*(volatile uint32_t *)0x400000F0u != 0x600DCAFEu)
        ;

    for (uint32_t i = 0; i < 64u; i++)
    {
        *(volatile uint32_t *)(DDR_BASE + i * 4u) = i * 4u;
        bram_buf[i] = i * 4u;
    }
    printf("L:INIT_DONE\r\n");

    uint32_t t0, dt;

    /* 1) 空循环（循环+store 开销） */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        sink = i;
    dt = CLINT_MTIME_LO - t0;
    printf("L:OVH=%u\r\n", dt / N);

    /* 2) BRAM 读（扫描 64 字） */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        sink = bram_buf[i & 63u];
    dt = CLINT_MTIME_LO - t0;
    printf("L:BRAM_R=%u\r\n", dt / N);

    /* 3) DDR 读（扫描 64 字） */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        sink = *(volatile uint32_t *)(DDR_BASE + (i & 63u) * 4u);
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_R_SWEEP=%u\r\n", dt / N);

    /* 4) DDR 读（同一地址） */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        sink = *(volatile uint32_t *)DDR_BASE;
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_R_SAME=%u\r\n", dt / N);

    /* 5) DDR 依赖链读（地址由上一拍数据决定，纯延迟） */
    t0 = CLINT_MTIME_LO;
    {
        uint32_t addr = DDR_BASE;
        for (uint32_t i = 0; i < N; i++)
        {
            uint32_t v = *(volatile uint32_t *)addr;
            addr = DDR_BASE + (v & 0xFCu);
        }
        sink = addr;
    }
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_R_CHAIN=%u\r\n", dt / N);

    /* 6) DDR 写（扫描） */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        *(volatile uint32_t *)(DDR_BASE + (i & 63u) * 4u) = i;
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_W=%u\r\n", dt / N);

    /* 7) DDR 读改写（同址） */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
    {
        volatile uint32_t *p = (volatile uint32_t *)DDR_BASE;
        *p = *p + 1u;
    }
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_RMW=%u\r\n", dt / N);

    /* 8) DDR 字节读 */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        sink = *(volatile uint8_t *)(DDR_BASE + (i & 63u));
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_R8=%u\r\n", dt / N);

    /* 9) DDR 半字读 */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        sink = *(volatile uint16_t *)(DDR_BASE + ((i & 31u) * 2u));
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_R16=%u\r\n", dt / N);

    /* 10) DDR 字节写 */
    t0 = CLINT_MTIME_LO;
    for (uint32_t i = 0; i < N; i++)
        *(volatile uint8_t *)(DDR_BASE + (i & 63u)) = (uint8_t)i;
    dt = CLINT_MTIME_LO - t0;
    printf("L:DDR_W8=%u\r\n", dt / N);

    printf("L:DONE\r\n");
    for (;;)
        ;
}
