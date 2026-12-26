// mb_handshake.c - 核侧 READY 广播接收与 ACK 验证（B1，opt-in 应用）
//
// 协议定义见 docs/gp0_mailbox_protocol.md §4：
//   PS 侧（FSBL 变体 fsbl_ready_v1）写合法三寄存器：
//       PS_SEQ_W<-seq、PS_CMD<-MB_CMD_DDR_READY、PS_PAYLOAD<-ver|ddr_ok
//   核侧（本程序）读取校验后回写属主寄存器应答：
//       PL_SEQ_R<-seq（回显）、PL_PAYLOAD<-ACK 常量、PL_STATUS busy 1->0
//
// 安全边界：同 mb_loopback.c——不进验收 bit、不触碰 GP0 aperture；
//   魔数门控沿用生产路径（门 #1），mailbox READY 为门 #2（并存形态）。
//   跨侧负向测试不在本应用做（由仿真 S10 承担）。
#include "soc.h"

#define MB_CMD_DDR_READY     0xC0DE0100u   /* PS_CMD: READY 广播命令码 */
#define HS_PAY_VER_MASK  0xFFFF0000u
#define HS_PAY_V1        0x00010000u   /* PAYLOAD 高半字: 协议版本 1.x */
#define HS_ACK_VAL       0x41434B31u   /* PL_PAYLOAD: "ACK1" */

static void delay_sec(uint32_t s)
{
    uint32_t t0 = CLINT_MTIME_LO;
    uint32_t span = s * 50000000u;   /* mtime = 50 MHz */
    while ((uint32_t)(CLINT_MTIME_LO - t0) < span)
        ;
}

int main(void)
{
    uint32_t v, cmd, seq, pay, hb0, hb1, sr, sp, st;
    int i;

    printf("HS:BOOT\r\n");

    /* 门 #1：生产魔数（不变，P3-1 已验收路径） */
    v = 0;
    for (i = 0; i < 60; i++) {
        v = *(volatile uint32_t *)0x400000F0u;
        if (v == 0x600DCAFEu) break;
        delay_sec(1);
    }
    if (v != 0x600DCAFEu) {
        printf("HS:NO_MAGIC %08x\r\n", v);
        for (;;)
            ;
    }
    printf("HS:MAGIC_OK\r\n");

    /* 门 #2：mailbox READY 广播。窗口 150s：2026-12-13 v3 板测实测广播
     * 落地延迟 ~85-100s（settle 首块异常慢，机制未定案），30s 窗口曾致
     * NO_READY 错配。每 10 次轮询打印一次等待心跳（UART 活性证据）。 */
    cmd = 0;
    for (i = 0; i < 150; i++) {
        cmd = mb_read(MB_O_PS_CMD);
        if (cmd == MB_CMD_DDR_READY) break;
        if ((i % 10) == 9) printf("HS:POLL %d cmd=%08x\r\n", i + 1, (unsigned)cmd);
        delay_sec(1);
    }
    if (cmd != MB_CMD_DDR_READY) {
        printf("HS:NO_READY %08x\r\n", cmd);
        for (;;)
            ;
    }
    seq = mb_read(MB_O_PS_SEQ_W);
    pay = mb_read(MB_O_PS_PAYLOAD);
    printf("HS:READY seq=%08x pay=%08x %s ddr_ok=%u\r\n", seq, pay,
           ((pay & HS_PAY_VER_MASK) == HS_PAY_V1) ? "VER_OK" : "VER_BAD",
           (unsigned)(pay & 1u));

    /* ACK：busy 置位 -> 回显 seq + ACK 常量 -> busy 清零 -> 读回校验 */
    mb_write(MB_O_PL_STATUS, 0x1u);
    mb_write(MB_O_PL_SEQ_R, seq);
    mb_write(MB_O_PL_PAYLOAD, HS_ACK_VAL);
    mb_write(MB_O_PL_STATUS, 0x0u);
    sr = mb_read(MB_O_PL_SEQ_R);
    sp = mb_read(MB_O_PL_PAYLOAD);
    st = mb_read(MB_O_PL_STATUS);
    printf("HS:ACK seq_r=%08x pay=%08x status=%08x %s\r\n", sr, sp, st,
           (sr == seq && sp == HS_ACK_VAL && (st & 1u) == 0u) ? "OK" : "BAD");

    /* 心跳 sanity（自由运行 @clk） */
    hb0 = mb_read(MB_O_HEARTBEAT);
    delay_sec(1);
    hb1 = mb_read(MB_O_HEARTBEAT);
    printf("HS:HB %08x->%08x %s\r\n", hb0, hb1, (hb0 != hb1) ? "LIVE" : "FROZEN");

    printf("HS:DONE\r\n");
    for (;;)
        ;
}