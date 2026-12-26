/* mb_handshake_diag.c — 核侧邮箱握手诊断变体（仅限诊断，不进验收）
 *
 * 与生产版 sw/apps/mb_handshake.c 的差异（门 #2 单一逻辑区）：
 *   1) 轮询窗口 400 s（生产版 150 s）；
 *   2) V7:Ckk 诊断分支：CMD=0xC0DE0200|k 门铃时先读 PAYLOAD 再打印
 *      "V7:Ckk <dt>"，紧重 poll 不耗窗口预算（i--）；
 *   3) 窗口耗尽打印 HS:WINDOW_EXPIRED 后进入无限等待（每 100 次普通轮询
 *      打 HS:WAIT 心跳），迟到的 diag/广播仍会打印/ACK——适配节流场景的
 *      分钟级爬速。
 * 来源：v7/v8 诊断系（2026-12-13 节流调查期）；构建产物
 *   a3_sw/mb_handshake_v8.hex MD5 27581407a8e90bb569c76925b1a7b6b9（text=10132），
 *   配套 bit mb_diag_tlm2.bit MD5 28D685EF7EABCCC07A9FA6FE3BC3E049。
 * 构建：verify/diag_b1_throttle/b1_v8_app_build.sh；指针切换 b1_v8_pointer.sh。
 * 节流机制已于 2026-12-13 定案（台账 §9，仓库镜像 verify/diag_b1_throttle/）；
 * 本变体保留作复现取证预案。
 */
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

    /* 门 #2：mailbox READY 广播。窗口 400s（v7 诊断版）：板测实测间歇性
     * 节流可把 settle 拖至分钟级（机制排查中），150s 窗口曾致 NO_READY
     * 错配。V7:Ckk 行为 FSBL 逐块遥测（mailbox diag 通道：PAY=dt 先行、
     * CMD=0xC0DE0200|k 门铃）。diag 轮询不耗窗口预算（i--），紧重poll
     * 捕获连续块。每 10 次普通轮询打印等待心跳（UART 活性证据）。 */
    cmd = 0;
    for (i = 0; i < 400; i++) {
        cmd = mb_read(MB_O_PS_CMD);
        if ((cmd & 0xFFFFFF00u) == 0xC0DE0200u) {
            pay = mb_read(MB_O_PS_PAYLOAD);
            printf("V7:C%02X %08X\r\n", (unsigned)(cmd & 0xFFu), (unsigned)pay);
            i--;
            continue;
        }
        if (cmd == MB_CMD_DDR_READY) break;
        if ((i % 10) == 9) printf("HS:POLL %d cmd=%08x\r\n", i + 1, (unsigned)cmd);
        delay_sec(1);
    }
    if (cmd != MB_CMD_DDR_READY) {
        /* v8 诊断模式：窗口耗尽但 FSBL 可能仍在爬速（实测安全段可 >400s）。
         * 无限续等服务 mailbox：迟到的 V7 diag 与最终广播仍打印/ACK。
         * 每 100 次普通轮询打一次等待心跳。 */
        int j;
        printf("HS:WINDOW_EXPIRED %08x\r\n", cmd);
        for (j = 0;; j++) {
            cmd = mb_read(MB_O_PS_CMD);
            if ((cmd & 0xFFFFFF00u) == 0xC0DE0200u) {
                pay = mb_read(MB_O_PS_PAYLOAD);
                printf("V7:C%02X %08X\r\n", (unsigned)(cmd & 0xFFu), (unsigned)pay);
                continue;
            }
            if (cmd == MB_CMD_DDR_READY) break;
            if ((j % 100) == 99) printf("HS:WAIT %d cmd=%08x\r\n", j + 1, (unsigned)cmd);
            delay_sec(1);
        }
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