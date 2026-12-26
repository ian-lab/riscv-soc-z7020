// mb_loopback.c - 核侧 GP0 mailbox 自检（C2 安全子集，opt-in 应用）
//
// 目的：在不依赖 PS 侧写入的前提下验证核侧邮箱页（0xF010_0000，demux 分支 6）
//       的可达性与寄存器语义：MB_ID 常量、心跳活性、属主寄存器写读回、
//       PL_STATUS busy 握手冒烟。所有输出只走 PL UART。
//
// 安全边界：
//   - 本应用不进验收 bit（CoreMark 生产路径不变），单独构建、单独烧写运行。
//   - 只访问 SoC 内部 0xF010_0000 页；不触碰 GP0 aperture（PS 侧 0x4000_00xx）
//     ——已知 CPU 发起的 GP0 访问存在 wedge 风险（定性中，见
//     docs/gp0_mailbox_protocol.md §6）。
//   - 魔数门控沿用生产路径（FSBL 写 0x600DCAFE -> DDR 物理 0x100000F0，
//     SoC 别名 0x400000F0 轮询；P3-1 已验收）。
//   - 跨侧写负向测试不在本应用做：核侧总线是否把 SLVERR 传播到 load/store
//     取决于 riscv_soc 错误处理约定（未核实），该覆盖由仿真 S10 承担。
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
    uint32_t v, id, hb0, hb1, seq_r, pay;
    int i;

    printf("MB:BOOT\r\n");

    /* 生产门控：等 FSBL 就绪魔数（最多 60 s） */
    v = 0;
    for (i = 0; i < 60; i++) {
        v = *(volatile uint32_t *)0x400000F0u;
        if (v == 0x600DCAFEu) break;
        delay_sec(1);
    }
    if (v != 0x600DCAFEu) {
        printf("MB:NO_MAGIC %08x\r\n", v);
        for (;;)
            ;
    }
    printf("MB:MAGIC_OK\r\n");

    /* 1. 通路身份常量 */
    id = mb_read(MB_O_MB_ID);
    printf("MB:ID=%08x %s\r\n", id, (id == MB_ID_VALUE) ? "OK" : "BAD");

    /* 2. 心跳活性：两次读取必须不同（自由运行 @clk） */
    hb0 = mb_read(MB_O_HEARTBEAT);
    delay_sec(1);
    hb1 = mb_read(MB_O_HEARTBEAT);
    printf("MB:HB %08x->%08x %s\r\n", hb0, hb1, (hb0 != hb1) ? "LIVE" : "FROZEN");

    /* 3. 属主寄存器写读回（PL_SEQ_R / PL_PAYLOAD，核侧属主） */
    mb_write(MB_O_PL_SEQ_R, 0xC0DE0001u);
    mb_write(MB_O_PL_PAYLOAD, 0x5A5Au);
    seq_r = mb_read(MB_O_PL_SEQ_R);
    pay   = mb_read(MB_O_PL_PAYLOAD);
    printf("MB:SEQ_R=%08x PAYLOAD=%08x %s\r\n", seq_r, pay,
           (seq_r == 0xC0DE0001u && pay == 0x5A5Au) ? "RW_OK" : "RW_BAD");

    /* 4. PL_STATUS busy 握手冒烟：置位可见、清零生效 */
    mb_write(MB_O_PL_STATUS, 0x1u);              /* busy=1 */
    v = mb_read(MB_O_PL_STATUS);
    mb_write(MB_O_PL_STATUS, 0x0u);              /* clear */
    printf("MB:STATUS busy_seen=%u %s\r\n", v & 1u,
           ((v & 1u) && (mb_read(MB_O_PL_STATUS) == 0u)) ? "OK" : "BAD");

    printf("MB:DONE\r\n");
    for (;;)
        ;
}