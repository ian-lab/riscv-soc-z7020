// a3_perf.c - 性能计数器自检 / DDR 访问统计
// 计数器映射：0xF000_0030 mcycle, 0x34 minstret, 0x38 DDR访问数,
//             0x3C DDR等待周期, 0x40 分支数, 0x44 DDR读, 0x48 DDR写
#include "soc.h"

#define DDR_BASE 0x40002000u
#define N        1000u

static volatile uint32_t sink;

#define C(i) (*(volatile uint32_t *)(0xF0000030u + 4u * (i)))

int main(void)
{
    printf("P:BOOT\r\n");
    while (*(volatile uint32_t *)0x400000F0u != 0x600DCAFEu)
        ;
    for (uint32_t i = 0; i < 64u; i++)
        *(volatile uint32_t *)(DDR_BASE + i * 4u) = i;

    uint32_t m0, i0, a0, w0, b0, r0, x0;
    uint32_t m1, i1, a1, w1, b1, r1, x1;

    /* ALU 循环：CPI 基线 */
    m0 = C(0); i0 = C(1);
    for (uint32_t k = 0; k < N; k++)
        sink = sink + k;
    m1 = C(0); i1 = C(1);
    printf("P:ALU cyc=%u inst=%u\r\n", m1 - m0, i1 - i0);

    /* DDR 读循环 */
    m0 = C(0); i0 = C(1); a0 = C(2); w0 = C(3); b0 = C(4); r0 = C(5); x0 = C(6);
    for (uint32_t k = 0; k < N; k++)
        sink = *(volatile uint32_t *)(DDR_BASE + (k & 63u) * 4u);
    m1 = C(0); i1 = C(1); a1 = C(2); w1 = C(3); b1 = C(4); r1 = C(5); x1 = C(6);
    printf("P:RD cyc=%u inst=%u acc=%u rd=%u wr=%u wait=%u br=%u\r\n",
           m1 - m0, i1 - i0, a1 - a0, r1 - r0, x1 - x0, w1 - w0, b1 - b0);

    /* DDR 写循环 */
    m0 = C(0); i0 = C(1); a0 = C(2); w0 = C(3); b0 = C(4); r0 = C(5); x0 = C(6);
    for (uint32_t k = 0; k < N; k++)
        *(volatile uint32_t *)(DDR_BASE + (k & 63u) * 4u) = k;
    m1 = C(0); i1 = C(1); a1 = C(2); w1 = C(3); b1 = C(4); r1 = C(5); x1 = C(6);
    printf("P:WR cyc=%u inst=%u acc=%u rd=%u wr=%u wait=%u br=%u\r\n",
           m1 - m0, i1 - i0, a1 - a0, r1 - r0, x1 - x0, w1 - w0, b1 - b0);

    printf("P:DONE\r\n");
    for (;;)
        ;
}
