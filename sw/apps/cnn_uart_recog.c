/*============================================================================
 * cnn_uart_recog.c - P7: PC 手写 -> UART -> rv_cnn 硬件识别端到端演示
 *
 * 链路：PC 浏览器手写面板（canvas MNIST 风格归一化到 28x28 灰度）经 <COM_PORT> @115200 8N1
 *       发像素帧 -> 本固件收帧 -> 灌 IN_DATA(px>>1) -> GO -> 有界轮询 ->
 *       回 ARGMAX/CYCLES/LOGIT 帧。权重启动时灌一次（复用 P6 blob 布局，9,200 B）。
 *============================================================================
 * 帧格式（双向同一布局；CKS = magic 之后全部字节累加和 mod 256）：
 *   EB 90 | CMD(1) | STATUS(1) | LEN_LO LEN_HI(u16 LE) | PAYLOAD(LEN B) | CKS(1)
 *
 * PC->板卡 请求（STATUS 字段恒 0，固件忽略）：
 *   CMD I(0x49) LEN=784 : payload=像素 0..255，白字黑底，行主序 28x28
 *   CMD T(0x54) LEN=1   : payload=[图号 0..9]，内置 MNIST 自测（cnn_test_px）
 *   CMD E(0x45) LEN=N   : payload 原样回显（链路 bring-up 用）
 *
 * board->PC 响应：
 *   I/T ok: STATUS=0, payload(45B)=ARGMAX(1)+CYCLES(u32 LE)+LOGIT[0..9](i32 LE x10)
 *   I/T err: STATUS!=0: 1 输入未满 2 权重未满 3 busy-GO 4 非全字写
 *                       99 轮询超时 103 图号越界
 *   E: STATUS=0, payload=回显字节
 *   NAK: CMD N(0x4E) STATUS=code LEN=0: 101 校验错 102 未知CMD 104 长度非法
 *                                        105 I 帧长 != 784
 *
 * 纪律：
 *  - stop-and-wait：PC 必须等当前帧响应后再发下一帧。RX 为单字节寄存器无 FIFO，
 *    引擎+响应忙窗 ~11ms/帧；流水连发会丢字节（协议层约束，v1 不加 RX FIFO）。
 *  - 启动 banner 后 TX 只发协议帧＋每次识别一行 ASCII 调试日志（调试日志在响应帧
 *    之前打印，保证下一帧到达时板卡已回到空闲 getc；解析方按 magic 重同步）。
 *  - RX 阻塞 getc；半帧挂起需复位板卡恢复（v1 简化）。
 *============================================================================*/
#include <stdint.h>
#include "soc.h"
#ifdef FASHION_MODEL
#include "cnn_weights_f.h"
#include "cnn_test_f.h"
#else
#include "cnn_weights.h"
#include "cnn_test.h"
#endif

/* ---- 权重 blob 布局（与 rv_cnn.v localparam WB_* 严格一致；共 9,200 B = 2,300 字）---- */
#define BLOB_W1_OFF      0        /* cnn_w1: 72 B int8    */
#define BLOB_B1_OFF      72       /* cnn_b1: 8 x i32 LE   */
#define BLOB_W2_OFF      104      /* cnn_w2: 1,152 B int8 */
#define BLOB_B2_OFF      1256     /* cnn_b2: 16 x i32 LE  */
#define BLOB_W3_OFF      1320     /* cnn_w3: 7,840 B int8 */
#define BLOB_B3_OFF      9160     /* cnn_b3: 10 x i32 LE  */
#define BLOB_TOTAL       9200
#define IMG_BYTES        784u
#define POLL_LIMIT       2000000u           /* 有界轮询上限（~6x 引擎预算）*/

/* ---- 协议常量 ---- */
#define FRAME_M0         0xEBu
#define FRAME_M1         0x90u
#define MAX_PAYLOAD      1024u
#define CMD_IMG          'I'
#define CMD_TEST         'T'
#define CMD_ECHO         'E'
#define CMD_NAK          'N'
#define ST_CKS           101u   /* NAK: 校验错 */
#define ST_CMD           102u   /* NAK: 未知 CMD */
#define ST_LEN           104u   /* NAK: 长度非法（超缓冲/命令长度不符）*/
#define ST_IMGLEN        105u   /* NAK: I 帧长 != 784 */
#define ST_IDX           103u   /* NAK: T 图号越界 */
#define ST_POLL          99u    /* 响应: 轮询超时 */

static uint8_t rxbuf[MAX_PAYLOAD];
static uint8_t g_cmd, g_stat;
static uint16_t g_len;
static uint8_t g_cks;

/* blob 字节按需分段拼装（不复制大数组，BRAM 预算敏感）。
 * bias 区经扁平 cast 取字节：RV32 LE 连续存储 == LE 编码。
 * 边界为严格六段划分（原 demo blob_byte 依赖 rodata 连续布局跨段别名读取，
 * 数值正确但属 UB；本文件不沿用）。 */
static uint8_t blob_byte(int b)
{
    if (b < BLOB_B1_OFF) return ((const uint8_t *)cnn_w1)[b];
    if (b < BLOB_W2_OFF) return ((const uint8_t *)cnn_b1)[b - BLOB_B1_OFF];
    if (b < BLOB_B2_OFF) return ((const uint8_t *)cnn_w2)[b - BLOB_W2_OFF];
    if (b < BLOB_W3_OFF) return ((const uint8_t *)cnn_b2)[b - BLOB_B2_OFF];
    if (b < BLOB_B3_OFF) return ((const uint8_t *)cnn_w3)[b - BLOB_W3_OFF];
    return ((const uint8_t *)cnn_b3)[b - BLOB_B3_OFF];
}

static int load_weights(void)
{
    int w;
    SOC_CNN_CTRL = SOC_CNN_CLR_WT;              /* 位单独写，勿组合 */
    for (w = 0; w < BLOB_TOTAL / 4; w++) {
        uint32_t v = (uint32_t)blob_byte(4 * w)
                   | ((uint32_t)blob_byte(4 * w + 1) << 8)
                   | ((uint32_t)blob_byte(4 * w + 2) << 16)
                   | ((uint32_t)blob_byte(4 * w + 3) << 24);
        SOC_CNN_WT_DATA = v;                    /* LSB first：字节 b -> 字 b>>2 lane b&3 */
    }
    return ((int)SOC_CNN_WT_CNT == BLOB_TOTAL);
}

/* 量化预移位（px>>1）由 CPU 侧完成，与 P6 demo 相同；IN_CNT 由硬件在 GO 时校验 */
static void load_image_buf(const uint8_t *px)
{
    int w;
    SOC_CNN_CTRL = SOC_CNN_CLR_IN;
    for (w = 0; w < (int)(IMG_BYTES / 4); w++) {
        uint32_t v = (uint32_t)(px[4 * w] >> 1)         /* 量化预移位 CPU 侧完成 */
                   | ((uint32_t)(px[4 * w + 1] >> 1) << 8)
                   | ((uint32_t)(px[4 * w + 2] >> 1) << 16)
                   | ((uint32_t)(px[4 * w + 3] >> 1) << 24);
        SOC_CNN_IN_DATA = v;
    }
}

/* GO + 有界轮询；返回 0=done，负数=错误码（-99=轮询超时）*/
static int run_engine(uint32_t *cycles_out, int32_t *logits_out)
{
    uint32_t spin = 0;
    int i;

    SOC_CNN_CTRL = SOC_CNN_GO;
    while (1) {
        uint32_t st = SOC_CNN_STATUS;
        if (st & SOC_CNN_ST_ERR)
            return -((int)((st >> 4) & 0xFu));
        if (st & SOC_CNN_ST_DONE)
            break;
        if (++spin >= POLL_LIMIT)
            return -99;
    }
    *cycles_out = SOC_CNN_CYCLES;
    for (i = 0; i < 10; i++)
        logits_out[i] = (int32_t)SOC_CNN_LOGIT(i);
    return 0;
}

static int argmax10(const int32_t *v)
{
    int best = 0;
    int i;
    for (i = 1; i < 10; i++)
        if (v[i] > v[best]) best = i;
    return best;
}

static void tx_u8(uint8_t v) { uart_putc((char)v); }

/* CKS = magic 之后全部字节（CMD..PAYLOAD 末）累加和 mod 256，双向一致 */
static void tx_frame(uint8_t cmd, uint8_t status, const uint8_t *payload, uint16_t len)
{
    uint16_t i;
    uint8_t cks = 0;
    tx_u8(FRAME_M0);
    tx_u8(FRAME_M1);
    tx_u8(cmd);     cks = (uint8_t)(cks + cmd);
    tx_u8(status);  cks = (uint8_t)(cks + status);
    tx_u8((uint8_t)(len & 0xFF)); cks = (uint8_t)(cks + (uint8_t)(len & 0xFF));
    tx_u8((uint8_t)(len >> 8));   cks = (uint8_t)(cks + (uint8_t)(len >> 8));
    for (i = 0; i < len; i++) { tx_u8(payload[i]); cks = (uint8_t)(cks + payload[i]); }
    tx_u8(cks);
}

static void nak(uint8_t code) { tx_frame(CMD_NAK, code, (const uint8_t *)"", 0); }

/* 收一帧：状态机 EB->90->HDR(4B)->DATA->CKS；校验错发 NAK(101) 后重新同步。
 * 返回 1=帧完整且校验通过（g_cmd/g_stat/g_len/rxbuf 有效）。 */
static int recv_frame(void)
{
    enum { RS_M0, RS_M1, RS_HDR, RS_DATA, RS_CKS };
    int st = RS_M0;
    uint16_t got = 0;
    uint8_t hdr[4];
    int hn = 0;

    for (;;) {
        uint8_t b = (uint8_t)uart_getc();

        switch (st) {
        case RS_M0:
            if (b == FRAME_M0) st = RS_M1;
            break;
        case RS_M1:
            if (b == FRAME_M1) { st = RS_HDR; hn = 0; g_cks = 0; }
            else if (b != FRAME_M0) st = RS_M0;
            break;
        case RS_HDR:
            hdr[hn++] = b;
            g_cks = (uint8_t)(g_cks + b);
            if (hn == 4) {
                g_cmd = hdr[0];
                g_stat = hdr[1];
                g_len = (uint16_t)((uint16_t)hdr[2] | ((uint16_t)hdr[3] << 8));
                if (g_len > MAX_PAYLOAD) { nak(ST_LEN); st = RS_M0; }
                else if (g_len == 0) { st = RS_CKS; }
                else { got = 0; st = RS_DATA; }
            }
            break;
        case RS_DATA:
            rxbuf[got++] = b;
            g_cks = (uint8_t)(g_cks + b);
            if (got == g_len) st = RS_CKS;
            break;
        case RS_CKS:
            st = RS_M0;
            if (b == g_cks) return 1;
            nak(ST_CKS);
            break;
        default:
            st = RS_M0;
            break;
        }
    }
}

/* I/T 通用：灌图 -> 引擎 -> 调试日志先行、响应帧在后（保证下一帧到达时板卡空闲）*/
static void run_and_respond(uint8_t cmd, const uint8_t *px)
{
    uint32_t cyc = 0;
    int32_t lg[10];
    uint8_t rsp[1 + 4 + 40];
    int rc, i;
    uint8_t st;

    load_image_buf(px);
    rc = run_engine(&cyc, lg);
    if (rc != 0) {
        st = (rc == -99) ? (uint8_t)ST_POLL : (uint8_t)(-rc);
        printf("recog err: cmd=%c rc=%d STATUS=0x%08x\r\n", cmd, rc, SOC_CNN_STATUS);
        tx_frame(cmd, st, (const uint8_t *)"", 0);
        return;
    }
    {
        int pred = argmax10(lg);
        rsp[0] = (uint8_t)pred;
        rsp[1] = (uint8_t)(cyc & 0xFFu);
        rsp[2] = (uint8_t)((cyc >> 8) & 0xFFu);
        rsp[3] = (uint8_t)((cyc >> 16) & 0xFFu);
        rsp[4] = (uint8_t)((cyc >> 24) & 0xFFu);
        for (i = 0; i < 10; i++) {
            uint32_t v = (uint32_t)lg[i];
            rsp[5 + 4 * i + 0] = (uint8_t)(v & 0xFFu);
            rsp[5 + 4 * i + 1] = (uint8_t)((v >> 8) & 0xFFu);
            rsp[5 + 4 * i + 2] = (uint8_t)((v >> 16) & 0xFFu);
            rsp[5 + 4 * i + 3] = (uint8_t)((v >> 24) & 0xFFu);
        }
        printf("recog: cmd=%c pred=%d cyc=%u logits=", cmd, pred, cyc);
        for (i = 0; i < 10; i++) printf("%d ", (int)lg[i]);
        printf("\r\n");
        tx_frame(cmd, 0, rsp, (uint16_t)sizeof(rsp));
    }
}

static void handle_frame(void)
{
    if (g_cmd == CMD_ECHO) {
        tx_frame(CMD_ECHO, 0, rxbuf, g_len);
        return;
    }
    if (g_cmd == CMD_TEST) {
        if (g_len != 1) { nak(ST_LEN); return; }
        if (rxbuf[0] >= CNN_NTEST) { nak(ST_IDX); return; }
        run_and_respond(CMD_TEST, cnn_test_px[rxbuf[0]]);
        return;
    }
    if (g_cmd == CMD_IMG) {
        if (g_len != IMG_BYTES) { nak(ST_IMGLEN); return; }
        run_and_respond(CMD_IMG, rxbuf);
        return;
    }
    nak(ST_CMD);
}

int main(void)
{
#ifdef FASHION_MODEL
    printf("=== P8 FASHION CNN RECOG (rv_cnn @50MHz via <COM_PORT>) ===\r\n");
#else
    printf("=== P7 UART CNN RECOG (rv_cnn @50MHz via <COM_PORT>) ===\r\n");
#endif
    printf("net: conv1(1->8,3x3) relu pool2 conv2(8->16,3x3) relu pool2 fc(784->10)\r\n");
    if (!load_weights()) {
        printf("FAIL: weights WT_CNT=%u expect=%d\r\n", SOC_CNN_WT_CNT, BLOB_TOTAL);
        for (;;) ;
    }
    printf("weights loaded: WT_CNT=%u/%d\r\n", SOC_CNN_WT_CNT, BLOB_TOTAL);
    printf("READY: frame=EB 90 CMD STAT LENLO LENHI PAYLOAD CKS @115200 8N1 stop-and-wait\r\n");
    for (;;) {
        if (recv_frame())
            handle_frame();
    }
    return 0;
}
