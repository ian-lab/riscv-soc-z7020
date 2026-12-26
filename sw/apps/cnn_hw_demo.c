/*============================================================================
 * cnn_hw_demo.c - P6 硬件 CNN 加速器板级验收演示（rv_cnn）
 *
 * 流程：灌权重 blob -> 逐图：灌输入（px>>1 量化预移位由 CPU 侧完成）-> GO ->
 *       有界轮询 -> 读 CYCLES/LOGIT[0..9]。
 * 校验双通道：vs 板级实测 SW 黄金（cnn_test_logits，docs/cnn_mnist_fpga.md §3）
 *       |hw-ref|<=1 容差 + argmax vs label；另断言十图 CYCLES 完全相等
 *       （tb_cnn 确定性预算 332,446/图 ≈ 6.6ms @50MHz）。
 * 本演示不经 DDR，无需 FSBL 魔数门控；结尾死循环保持板卡可观测。
 *============================================================================*/
#include <stdint.h>
#include "soc.h"
#include "cnn_weights.h"
#include "cnn_test.h"

/* ---- 权重 blob 布局（与 rv_cnn.v localparam WB_* 严格一致；共 9,200 B = 2,300 字）---- */
#define BLOB_W1_OFF      0        /* cnn_w1: 72 B int8    */
#define BLOB_B1_OFF      72       /* cnn_b1: 8 x i32 LE   */
#define BLOB_W2_OFF      104      /* cnn_w2: 1,152 B int8 */
#define BLOB_B2_OFF      1256     /* cnn_b2: 16 x i32 LE  */
#define BLOB_W3_OFF      1320     /* cnn_w3: 7,840 B int8 */
#define BLOB_B3_OFF      9160     /* cnn_b3: 10 x i32 LE  */
#define BLOB_TOTAL       9200
#define IN_TOTAL         784
#define HW_CYCLES_EXPECT 332446u            /* tb_cnn 确定性预算 */
#define SW_CYCLES_PER_IMG 4706769u          /* 板级实测软件基线（cnn_mnist_fpga.md）*/
#define POLL_LIMIT       2000000u           /* 有界轮询上限（~6x 引擎预算）*/

/* blob 字节按需分段拼装（不复制大数组，BRAM 预算敏感）。
 * bias 区经扁平 cast 取字节：RV32 LE 连续存储 == LE 编码。 */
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

static int load_image(int n)
{
    int w;
    const uint8_t *px = cnn_test_px[n];
    SOC_CNN_CTRL = SOC_CNN_CLR_IN;
    for (w = 0; w < IN_TOTAL / 4; w++) {
        uint32_t v = (uint32_t)(px[4 * w] >> 1)         /* 量化预移位 CPU 侧完成 */
                   | ((uint32_t)(px[4 * w + 1] >> 1) << 8)
                   | ((uint32_t)(px[4 * w + 2] >> 1) << 16)
                   | ((uint32_t)(px[4 * w + 3] >> 1) << 24);
        SOC_CNN_IN_DATA = v;
    }
    return ((int)SOC_CNN_IN_CNT == IN_TOTAL);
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
    for (int i = 1; i < 10; i++)
        if (v[i] > v[best]) best = i;
    return best;
}

int main(void)
{
    int n, correct = 0, bad = 0, det_ok = 1;
    int32_t hw[10];
    uint32_t cyc_prev = 0;
    uint64_t t0, t1;
    uint32_t wall;

    printf("=== P6 HW CNN DEMO (rv_cnn @50MHz) ===\r\n");
    printf("net: conv1(1->8,3x3) relu pool2 conv2(8->16,3x3) relu pool2 fc(784->10)\r\n");
    printf("sw shifts: input=%d sw1=%d sw2=%d sw3=%d sa1=%d sa2=%d sa3=%d\r\n",
           CNN_INPUT_SHIFT, CNN_SW1, CNN_SW2, CNN_SW3,
           CNN_SA1, CNN_SA2, CNN_SA3);
    printf("hw budget: %u cycles/image (~%.1f ms), SW baseline %u cycles/image\r\n",
           HW_CYCLES_EXPECT, (float)HW_CYCLES_EXPECT / 50000.0f, SW_CYCLES_PER_IMG);

    t0 = clint_mtime();
    if (!load_weights()) {
        printf("FAIL: weights load WT_CNT=%u expect=%d\r\n",
               SOC_CNN_WT_CNT, BLOB_TOTAL);
        printf("RUN_FAIL\r\nCNN_HW_DONE\r\n");
        for (;;) ;
    }
    printf("weights loaded: WT_CNT=%u/%d\r\n", SOC_CNN_WT_CNT, BLOB_TOTAL);

    for (n = 0; n < CNN_NTEST; n++) {
        const int32_t *ref = cnn_test_logits[n];
        int pred, label, i, maxdev = 0;
        uint32_t cyc = 0;
        int rc;

        if (!load_image(n)) {
            printf("case %2d: FAIL in-load IN_CNT=%u\r\n", n, SOC_CNN_IN_CNT);
            bad++;
            continue;
        }
        rc = run_engine(&cyc, hw);
        if (rc != 0) {
            printf("case %2d: FAIL engine rc=%d STATUS=0x%08x\r\n",
                   n, rc, SOC_CNN_STATUS);
            bad++;
            continue;
        }
        for (i = 0; i < 10; i++) {
            int32_t d = hw[i] - ref[i];
            if (d < 0) d = -d;
            if (d > maxdev) maxdev = d;
        }
        pred = argmax10(hw);
        label = cnn_test_label[n];
        if (pred == label && maxdev <= 1)
            correct++;
        else
            bad++;
        if (n > 0 && cyc != cyc_prev)
            det_ok = 0;
        cyc_prev = cyc;
        printf("case %2d: label=%d pred=%d %s dev<=%d cyc=%u hw=",
               n, label, pred, (pred == label) ? "OK" : "WRONG", maxdev, cyc);
        for (i = 0; i < 10; i++)
            printf("%d ", (int)hw[i]);
        printf("\r\n");
    }

    t1 = clint_mtime();
    wall = (uint32_t)((t1 - t0) / CNN_NTEST);
    printf("----\r\n");
    printf("argmax+tolerance(dev<=1): %d/%d pass, bad=%d\r\n",
           correct, CNN_NTEST, bad);
    printf("determinism: CYCLES equal across images: %s (%u, tb budget %u)\r\n",
           det_ok ? "YES" : "NO", cyc_prev, HW_CYCLES_EXPECT);
    printf("end-to-end wall: %u ticks/image (incl. weight load + poll)\r\n", wall);
    if (cyc_prev > 0 && wall > 0)
        printf("speedup: %.2fx engine-only, %.2fx end-to-end\r\n",
               (float)SW_CYCLES_PER_IMG / (float)cyc_prev,
               (float)SW_CYCLES_PER_IMG / (float)wall);
    else
        printf("speedup: n/a\r\n");
    if (correct == CNN_NTEST && det_ok && cyc_prev == HW_CYCLES_EXPECT)
        printf("RUN_PASS\r\n");
    else
        printf("RUN_FAIL\r\n");
    printf("CNN_HW_DONE\r\n");

    /* wait forever so the board stays observable */
    for (;;) ;
    return 0;
}
