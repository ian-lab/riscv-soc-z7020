/*============================================================================
 * cnn_infer.c - int8 two-layer CNN inference on RV32IM SoC
 *
 * Generated model: conv1(1->8,3x3,same) -> relu -> avgpool2
 *                  conv2(8->16,3x3,same) -> relu -> avgpool2
 *                  fc(784->10) -> argmax
 *
 * All arithmetic is int32 with power-of-two scaling (rshift with rounding),
 * matching the Python fixed_forward reference exactly.
 *============================================================================*/
#include <stdint.h>
#include "soc.h"
#include "cnn_weights.h"
#include "cnn_test.h"

/* ---------------- arithmetic helpers ---------------- */
static inline int32_t rshift_round(int32_t x, int s)
{
    if (s > 0)
        return (int32_t)(((int64_t)x + ((int64_t)1 << (s - 1))) >> s);
    if (s < 0)
        return x << (-s);
    return x;
}

/* ---------------- buffers (static, in bss) ---------------- */
/* input 28x28 after >>1 : int8 [0,127] */
static int8_t  in_buf[784];
static int8_t  in_pad[30 * 30];          /* padded 28+2 */
/* conv1 out 8x28x28 : int8 */
static int8_t  a1[8 * 28 * 28];
/* pool1 out 8x14x14 : int8 */
static int8_t  p1[8 * 14 * 14];
static int8_t  p1_pad[8 * 16 * 16];      /* 14+2 per channel */
/* conv2 out 16x14x14 : int8 */
static int8_t  a2[16 * 14 * 14];
/* pool2 out 16x7x7 : int8 */
static int8_t  p2[16 * 7 * 7];

/* ---------------- inference ---------------- */
static void cnn_infer(const uint8_t *px, int32_t *logits)
{
    int f, c, oy, ox, ky, kx, i;

    /* 1) input: pixel >> 1 into padded buffer */
    for (oy = 0; oy < 30; oy++) {
        for (ox = 0; ox < 30; ox++) {
            int8_t v = 0;
            if (oy >= 1 && oy <= 28 && ox >= 1 && ox <= 28) {
                int idx = (oy - 1) * 28 + (ox - 1);
                v = (int8_t)((int)px[idx] >> 1);
            }
            in_pad[oy * 30 + ox] = v;
        }
    }
    for (i = 0; i < 784; i++)
        in_buf[i] = (int8_t)((int)px[i] >> 1);

    /* 2) conv1: 8 filters, 3x3, same -> 8x28x28 */
    {
        int sh = (CNN_SW1 + CNN_INPUT_SHIFT) - CNN_SA1;
        for (f = 0; f < 8; f++) {
            const int8_t *wf = &cnn_w1[f * 9];
            for (oy = 0; oy < 28; oy++) {
                for (ox = 0; ox < 28; ox++) {
                    int32_t acc = cnn_b1[f];
                    const int8_t *row = &in_pad[oy * 30 + ox];
                    acc += (int32_t)wf[0] * row[0];
                    acc += (int32_t)wf[1] * row[1];
                    acc += (int32_t)wf[2] * row[2];
                    acc += (int32_t)wf[3] * row[30];
                    acc += (int32_t)wf[4] * row[31];
                    acc += (int32_t)wf[5] * row[32];
                    acc += (int32_t)wf[6] * row[60];
                    acc += (int32_t)wf[7] * row[61];
                    acc += (int32_t)wf[8] * row[62];
                    int32_t v = rshift_round(acc, sh);
                    if (v < 0) v = 0;
                    if (v > 127) v = 127;
                    a1[f * 784 + oy * 28 + ox] = (int8_t)v;
                }
            }
        }
    }

    /* 3) avgpool1: sum 2x2 >> 2 -> 8x14x14 */
    for (f = 0; f < 8; f++) {
        for (oy = 0; oy < 14; oy++) {
            for (ox = 0; ox < 14; ox++) {
                int32_t s =
                    a1[f * 784 + (2 * oy) * 28 + (2 * ox)] +
                    a1[f * 784 + (2 * oy) * 28 + (2 * ox + 1)] +
                    a1[f * 784 + (2 * oy + 1) * 28 + (2 * ox)] +
                    a1[f * 784 + (2 * oy + 1) * 28 + (2 * ox + 1)];
                p1[f * 196 + oy * 14 + ox] = (int8_t)rshift_round(s, 2);
            }
        }
    }

    /* 4) build padded p1 (16x16 per channel, zero border) */
    for (c = 0; c < 8; c++) {
        for (oy = 0; oy < 16; oy++) {
            for (ox = 0; ox < 16; ox++) {
                int8_t v = 0;
                if (oy >= 1 && oy <= 14 && ox >= 1 && ox <= 14)
                    v = p1[c * 196 + (oy - 1) * 14 + (ox - 1)];
                p1_pad[c * 256 + oy * 16 + ox] = v;
            }
        }
    }

    /* 5) conv2: 16 filters, 8 channels, 3x3, same -> 16x14x14 */
    {
        int sh = (CNN_SW2 + CNN_SA1) - CNN_SA2;
        for (f = 0; f < 16; f++) {
            const int8_t *wf = &cnn_w2[f * 72];
            for (oy = 0; oy < 14; oy++) {
                for (ox = 0; ox < 14; ox++) {
                    int32_t acc = cnn_b2[f];
                    for (c = 0; c < 8; c++) {
                        const int8_t *src = &p1_pad[c * 256 + oy * 16 + ox];
                        const int8_t *wc = &wf[c * 9];
                        acc += (int32_t)wc[0] * src[0];
                        acc += (int32_t)wc[1] * src[1];
                        acc += (int32_t)wc[2] * src[2];
                        acc += (int32_t)wc[3] * src[16];
                        acc += (int32_t)wc[4] * src[17];
                        acc += (int32_t)wc[5] * src[18];
                        acc += (int32_t)wc[6] * src[32];
                        acc += (int32_t)wc[7] * src[33];
                        acc += (int32_t)wc[8] * src[34];
                    }
                    int32_t v = rshift_round(acc, sh);
                    if (v < 0) v = 0;
                    if (v > 127) v = 127;
                    a2[f * 196 + oy * 14 + ox] = (int8_t)v;
                }
            }
        }
    }

    /* 6) avgpool2: sum 2x2 >> 2 -> 16x7x7 */
    for (f = 0; f < 16; f++) {
        for (oy = 0; oy < 7; oy++) {
            for (ox = 0; ox < 7; ox++) {
                int32_t s =
                    a2[f * 196 + (2 * oy) * 14 + (2 * ox)] +
                    a2[f * 196 + (2 * oy) * 14 + (2 * ox + 1)] +
                    a2[f * 196 + (2 * oy + 1) * 14 + (2 * ox)] +
                    a2[f * 196 + (2 * oy + 1) * 14 + (2 * ox + 1)];
                p2[f * 49 + oy * 7 + ox] = (int8_t)rshift_round(s, 2);
            }
        }
    }

    /* 7) FC: 784 -> 10 */
    {
        int sh = (CNN_SW3 + CNN_SA2) - CNN_SA3;
        for (f = 0; f < 10; f++) {
            int32_t acc = cnn_b3[f];
            const int8_t *wf = &cnn_w3[f * 784];
            for (i = 0; i < 784; i++)
                acc += (int32_t)wf[i] * (int32_t)p2[i];
            logits[f] = rshift_round(acc, sh);
        }
    }
}

static int argmax10(const int32_t *v)
{
    int best = 0;
    for (int i = 1; i < 10; i++)
        if (v[i] > v[best]) best = i;
    return best;
}

/* ---------------- main ---------------- */
int main(void)
{
    int correct = 0;
    uint32_t t0 = clint_mtime();

    printf("=== INT8 CNN MNIST INFERENCE ===\r\n");
    printf("weights: w1=72 w2=1152 w3=7840 (int8)\r\n");
    printf("shifts: input=%d sw1=%d sw2=%d sw3=%d sa1=%d sa2=%d sa3=%d\r\n",
           CNN_INPUT_SHIFT, CNN_SW1, CNN_SW2, CNN_SW3,
           CNN_SA1, CNN_SA2, CNN_SA3);

    for (int n = 0; n < CNN_NTEST; n++) {
        int32_t logits[10];
        cnn_infer(cnn_test_px[n], logits);
        int pred = argmax10(logits);
        int label = cnn_test_label[n];
        if (pred == label) correct++;
        printf("case %2d: label=%d pred=%d %s | logits=",
               n, label, pred, (pred == label) ? "OK" : "WRONG");
        for (int i = 0; i < 10; i++)
            printf("%d ", logits[i]);
        printf("\r\n");
    }

    uint32_t cycles = (uint32_t)(clint_mtime() - t0);
    printf("RESULT: %d/%d correct, total %u cycles, %.1f cycles/image\r\n",
           correct, CNN_NTEST, cycles, (float)cycles / CNN_NTEST);
    printf("CNN_DONE\r\n");

    /* wait forever so the board stays observable */
    for (;;) ;
    return 0;
}
