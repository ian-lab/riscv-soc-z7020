//============================================================================
// dma_demo.c - P5 DMA 引擎板级演示（S3，docs/P5_DMA_PLAN.md §5）
//
// 序列（一致性纪律完整演示，计划 §4）：
//   魔数门控 -> 错误寄存器自检 -> 三方向 DMA 轮次循环（墙钟 >=10s）
//   -> CPU memcpy 基线 -> 吞吐/加速比表 -> DMA:PASS_ALL 后挂起。
// 每轮：填源（CPU 缓存写）-> flush -> DMA -> (invalidate) -> CRC 校验。
// 方向编码同 rv_dma CTRL[1:0]：00=DDR->BRAM 01=BRAM->DDR 10=DDR->DDR。
// 编程纪律同 tb_dma.v dma_prog：先 SRC/DST/LEN，DIR 与 GO 分拍
// （go_pulse 当拍用 dir_q 寄存值，DIR+GO 同拍会按旧方向校验）。
//============================================================================
#include "soc.h"

// ---------------- DMA 寄存器窗口 0xF000_0060..0x7C ----------------
#define DMA_O_CTRL        0x00u
#define DMA_O_SRC         0x04u
#define DMA_O_DST         0x08u
#define DMA_O_LEN         0x0Cu
#define DMA_O_STATUS      0x10u
#define DMA_O_CYCLES      0x14u
#define DMA_O_BYTES_DONE  0x18u
#define DMA_BASE          0xF0000060u

#define DMA_DIR_DDR_BRAM  0u
#define DMA_DIR_BRAM_DDR  1u
#define DMA_DIR_DDR_DDR   2u
#define DMA_GO_BIT        4u

#define ST_BUSY   1u
#define ST_DONE   2u
#define ST_ERR    4u

static inline uint32_t dma_rd(uint32_t off) { return *(volatile uint32_t *)(DMA_BASE + off); }
static inline void dma_wr(uint32_t off, uint32_t v) { *(volatile uint32_t *)(DMA_BASE + off) = v; }

// ---------------- 缓冲区布局（避开魔数页 0x4000_0xxx / A2 结果寄存器） ----------------
#define XFER_LEN     16384u            /* 单笔传输字节数 */
#define WORDS        (XFER_LEN / 4u)
#define DDR_SRC      0x40004000u       /* T1 源   [0x40004000,0x40008000) */
#define BRAM_BUF_A   0x00006000u       /* T1 目的 [0x6000,0xA000) */
#define BRAM_BUF_B   0x0000A000u       /* T2 源   [0xA000,0xE000) */
/* [0xE000,0x10000) 留作栈余量（8KB，调用链浅） */
#define DDR_DST1     0x40018000u       /* T2 目的 [0x40018000,0x4001C000) */
#define DDR_SRC2     0x4002C000u       /* T3 源 = CPU 基线源 */
#define DDR_DST2     0x40040000u       /* T3 目的 = CPU 基线目的 */

#define SAL_T1       0x00000u          /* 各缓冲独立盐值：跨区污染可被 CRC 捕获 */
#define SAL_T2       0x10000u
#define SAL_T3       0x20000u

#define TICKS_PER_S      50000000u     /* mtime @ 50MHz */
#define RUN_MIN_S        10u           /* 验收判据：DMA 阶段墙钟 >= 10s */
#define PROG_EVERY_S     2u
#define T_BUSY_GUARD     (TICKS_PER_S / 10u)   /* busy 上升护栏 100ms */
#define T_XFER_MAX       (2u * TICKS_PER_S)    /* 单笔看门狗 2s（v1 RTL 无内置 watchdog） */
#define NBASE            256u          /* CPU 基线拷贝次数（~1-2s 量级） */

extern char _end[];                    /* link.ld 符号：应用镜像末尾 */

static volatile uint32_t sink;

static void delay_sec(uint32_t s)
{
    uint32_t t0 = CLINT_MTIME_LO;
    uint32_t span = s * TICKS_PER_S;
    while ((uint32_t)(CLINT_MTIME_LO - t0) < span)
        ;
}

// ---------------- 图案与 CRC-32（reflected, poly 0xEDB88320） ----------------
static uint32_t mk_pat(uint32_t i, uint32_t salt)
{
    uint32_t j = i + salt;
    return 0x12345678u ^ (j * 0x9E3779B9u) ^ (j << 7);
}

static uint32_t crc32_word(uint32_t c, uint32_t w)
{
    int k, j;
    for (j = 0; j < 4; j++) {
        c ^= (w >> (8 * j)) & 0xFFu;
        for (k = 0; k < 8; k++)
            c = (c & 1u) ? ((c >> 1) ^ 0xEDB88320u) : (c >> 1);
    }
    return c;
}

static uint32_t crc32_begin(void) { return 0xFFFFFFFFu; }
static uint32_t crc32_finish(uint32_t c) { return c ^ 0xFFFFFFFFu; }

// 填图案并同步累计期望 CRC（写侧即算，免二次遍历）
static uint32_t fill_pattern(volatile uint32_t *p, uint32_t salt)
{
    uint32_t c = crc32_begin(), i, w;
    for (i = 0; i < WORDS; i++) {
        w = mk_pat(i, salt);
        c = crc32_word(c, w);
        p[i] = w;
    }
    return crc32_finish(c);
}

// 读回校验：CRC + 逐字比对；失配打印前 3 个再汇总，返回 1=通过
static int check_pattern(const volatile uint32_t *p, uint32_t salt,
                         uint32_t exp_crc, const char *tag)
{
    uint32_t c = crc32_begin(), i, w, bad = 0;
    uint32_t first_i = 0, first_got = 0, first_exp = 0;
    int printed = 0;
    for (i = 0; i < WORDS; i++) {
        w = p[i];
        c = crc32_word(c, w);
        if (w != mk_pat(i, salt)) {
            if (bad == 0) { first_i = i; first_got = w; first_exp = mk_pat(i, salt); }
            bad++;
            if (printed < 3) {
                printf("%s MISMATCH i=%u got=%08x exp=%08x\r\n", tag, (unsigned)i,
                       (unsigned)w, (unsigned)mk_pat(i, salt));
                printed++;
            }
        }
    }
    if (crc32_finish(c) != exp_crc) {
        printf("%s CRC_BAD calc=%08x exp=%08x\r\n", tag, (unsigned)crc32_finish(c),
               (unsigned)exp_crc);
        return 0;
    }
    if (bad) {
        printf("%s BADWORDS=%u first i=%u got=%08x exp=%08x\r\n", tag, (unsigned)bad,
               (unsigned)first_i, (unsigned)first_got, (unsigned)first_exp);
        return 0;
    }
    return 1;
}

// ---------------- DMA 编程与等待（纪律同 tb_dma.v） ----------------
static void dma_prog(uint32_t dir, uint32_t src, uint32_t dst, uint32_t len)
{
    dma_wr(DMA_O_SRC, src);
    dma_wr(DMA_O_DST, dst);
    dma_wr(DMA_O_LEN, len);
    dma_wr(DMA_O_CTRL, dir);              /* 仅置 DIR（GO=0），与 GO 分拍 */
    __asm__ volatile ("fence w, w" ::: "memory");
    dma_wr(DMA_O_CTRL, dir | DMA_GO_BIT); /* GO */
    __asm__ volatile ("fence rw, rw" ::: "memory");
}

// 等完成：busy 上升护栏 -> 轮询 busy 落下且 done/err 出现；墙钟超时返回最后快照。
static uint32_t dma_wait(void)
{
    uint32_t t0 = CLINT_MTIME_LO, st;
    for (;;) {
        st = dma_rd(DMA_O_STATUS);
        if (st & ST_BUSY) break;
        if ((uint32_t)(CLINT_MTIME_LO - t0) >= T_BUSY_GUARD) return st;
    }
    t0 = CLINT_MTIME_LO;
    for (;;) {
        st = dma_rd(DMA_O_STATUS);
        if (!(st & ST_BUSY) && (st & (ST_DONE | ST_ERR))) break;
        if ((uint32_t)(CLINT_MTIME_LO - t0) >= T_XFER_MAX) break;
    }
    return st;
}

// 失败出口：大声挂起，绝不静默通过（AGENTS.md 验收纪律）
static void dma_hang(const char *why)
{
    printf("DMA:FAIL %s\r\n", why);
    for (;;)
        ;
}

int main(void)
{
    uint32_t v, st, st1, st2, st3, cyc[3], acc[3], rounds, el_s, last_prog, t_phase;
    uint32_t exp[3], m0, m1, cpu_cyc;
    uint64_t num64;
    int i, k, okall = 1;

    printf("DMA:BOOT\r\n");

    /* 门控 #1：生产魔数（P3-1/B3 同款纪律：60×1s 窗口，失败挂起） */
    v = 0;
    for (i = 0; i < 60; i++) {
        v = *(volatile uint32_t *)0x400000F0u;
        if (v == 0x600DCAFEu) break;
        delay_sec(1);
    }
    if (v != 0x600DCAFEu) {
        printf("DMA:NO_MAGIC %08x\r\n", (unsigned)v);
        for (;;)
            ;
    }
    printf("DMA:MAGIC_OK\r\n");

    /* 布局自检：应用镜像不得侵入 BRAM 缓冲窗（栈余量另留 8KB） */
    printf("DMA:LAYOUT _end=%08x\r\n", (unsigned)(uint32_t)&_end);
    if ((uint32_t)(uint32_t)&_end + 0x100u > BRAM_BUF_A)
        dma_hang("BRAM_OVERRUN");

    /* 错误寄存器自检：未对齐 LEN 应 err=1/code=1 且不置 done（失败 GO 语义）。
     * 失败 GO 不升 busy，故直接短窗轮询 STATUS。 */
    dma_prog(DMA_DIR_DDR_DDR, DDR_SRC2, DDR_DST2, 3u);
    st = 0;
    for (i = 0; i < 1000; i++) {
        st = dma_rd(DMA_O_STATUS);
        if (st & (ST_ERR | ST_DONE | ST_BUSY)) break;
    }
    printf("DMA:ERRCHK status=%08x\r\n", (unsigned)st);
    if (!((st & ST_ERR) && (((st >> 4) & 0xFu) == 1u) && !(st & ST_DONE)))
        dma_hang("ERRCHK");
    printf("DMA:ERRCHK ok\r\n");

    /* ---------------- 三方向 DMA 轮次循环（墙钟 >= RUN_MIN_S） ---------------- */
    cyc[0] = cyc[1] = cyc[2] = 0;
    acc[0] = acc[1] = acc[2] = 0;
    exp[0] = exp[1] = exp[2] = 0;
    rounds = 0;
    last_prog = 0;
    t_phase = CLINT_MTIME_LO;
    for (;; rounds++) {
        /* --- T1 DDR->BRAM：填源(缓存写)->flush->DMA->读回校验(BRAM 不经 cache) --- */
        exp[0] = fill_pattern((volatile uint32_t *)DDR_SRC, SAL_T1);
        soc_dcache_flush();
        dma_prog(DMA_DIR_DDR_BRAM, DDR_SRC, BRAM_BUF_A, XFER_LEN);
        st = st1 = dma_wait();
        if ((st & (ST_DONE | ST_ERR)) != ST_DONE || dma_rd(DMA_O_BYTES_DONE) != XFER_LEN)
            dma_hang("T1 transfer");
        cyc[0] += dma_rd(DMA_O_CYCLES);
        acc[0] += XFER_LEN;
        if (!check_pattern((const volatile uint32_t *)BRAM_BUF_A, SAL_T1, exp[0], "DMA:T1"))
            dma_hang("T1 crc");

        /* --- T2 BRAM->DDR：填 BRAM 源(直写,不经 cache)->DMA->invalidate->读回校验 --- */
        exp[1] = fill_pattern((volatile uint32_t *)BRAM_BUF_B, SAL_T2);
        dma_prog(DMA_DIR_BRAM_DDR, BRAM_BUF_B, DDR_DST1, XFER_LEN);
        st = st2 = dma_wait();
        if ((st & (ST_DONE | ST_ERR)) != ST_DONE || dma_rd(DMA_O_BYTES_DONE) != XFER_LEN)
            dma_hang("T2 transfer");
        cyc[1] += dma_rd(DMA_O_CYCLES);
        acc[1] += XFER_LEN;
        soc_dcache_invalidate();
        if (!check_pattern((const volatile uint32_t *)DDR_DST1, SAL_T2, exp[1], "DMA:T2"))
            dma_hang("T2 crc");

        /* --- T3 DDR->DDR：填源->flush->DMA->invalidate->读回校验 --- */
        exp[2] = fill_pattern((volatile uint32_t *)DDR_SRC2, SAL_T3);
        soc_dcache_flush();
        dma_prog(DMA_DIR_DDR_DDR, DDR_SRC2, DDR_DST2, XFER_LEN);
        st = st3 = dma_wait();
        if ((st & (ST_DONE | ST_ERR)) != ST_DONE || dma_rd(DMA_O_BYTES_DONE) != XFER_LEN)
            dma_hang("T3 transfer");
        cyc[2] += dma_rd(DMA_O_CYCLES);
        acc[2] += XFER_LEN;
        soc_dcache_invalidate();
        if (!check_pattern((const volatile uint32_t *)DDR_DST2, SAL_T3, exp[2], "DMA:T3"))
            dma_hang("T3 crc");

        /* 首轮明细 + 周期进度（UART 流量可控：<= 每 2s 一行） */
        if (rounds == 0) {
            printf("DMA:T1 status=%08x bytes=%u cycles=%u crc=%08x PASS\r\n",
                   (unsigned)st1, (unsigned)XFER_LEN, (unsigned)cyc[0], (unsigned)exp[0]);
            printf("DMA:T2 status=%08x bytes=%u cycles=%u crc=%08x PASS\r\n",
                   (unsigned)st2, (unsigned)XFER_LEN, (unsigned)cyc[1], (unsigned)exp[1]);
            printf("DMA:T3 status=%08x bytes=%u cycles=%u crc=%08x PASS\r\n",
                   (unsigned)st3, (unsigned)XFER_LEN, (unsigned)cyc[2], (unsigned)exp[2]);
        }
        el_s = (uint32_t)(CLINT_MTIME_LO - t_phase) / TICKS_PER_S;
        if (el_s >= RUN_MIN_S)
            break;
        if (el_s - last_prog >= PROG_EVERY_S) {
            last_prog = el_s;
            printf("DMA:PROG r=%u el=%us\r\n", (unsigned)rounds, (unsigned)el_s);
        }
    }

    /* ---------------- CPU memcpy 基线（与 T3 同区同长，mcycle 计时） ---------------- */
    exp[2] = fill_pattern((volatile uint32_t *)DDR_SRC2, SAL_T3);
    soc_dcache_flush();
    m0 = *(volatile uint32_t *)0xF0000030u;   /* mcycle */
    for (k = 0; k < (int)NBASE; k++) {
        {
            const volatile uint32_t *s = (const volatile uint32_t *)DDR_SRC2;
            volatile uint32_t *d = (volatile uint32_t *)DDR_DST2;
            for (i = 0; i < (int)WORDS; i++)
                d[i] = s[i];
        }
    }
    m1 = *(volatile uint32_t *)0xF0000030u;
    cpu_cyc = m1 - m0;
    soc_dcache_invalidate();
    if (!check_pattern((const volatile uint32_t *)DDR_DST2, SAL_T3, exp[2], "DMA:CPU"))
        dma_hang("CPU baseline crc");

    /* ---------------- 吞吐表（MB/s×100 定点；bytes*50/cyc = MB/s） ---------------- */
    /* 总轮数＝末轮 0-based 索引＋1（break 时 rounds 为循环变量值） */
    printf("DMA:ROUNDS %u el=%us\r\n", (unsigned)(rounds + 1u),
           (unsigned)((uint32_t)(CLINT_MTIME_LO - t_phase) / TICKS_PER_S));
    for (k = 0; k < 3; k++) {
        num64 = (uint64_t)acc[k] * 5000u;               /* x100 定点分子 */
        uint32_t mbs = (cyc[k] ? (uint32_t)(num64 / cyc[k]) : 0);
        printf("DMA:T%d_MBS %u.%02u cyc=%u bytes=%u\r\n", k + 1,
               (unsigned)(mbs / 100u), (unsigned)(mbs % 100u),
               (unsigned)cyc[k], (unsigned)acc[k]);
    }
    {
        uint64_t n2 = (uint64_t)acc[2] * 5000u;
        uint32_t dma_mbs = (cyc[2] ? (uint32_t)(n2 / cyc[2]) : 0);
        uint32_t cpu_mbs = (cpu_cyc ? (uint32_t)(((uint64_t)NBASE * XFER_LEN * 5000u) / cpu_cyc) : 0);
        uint32_t sp = (cpu_mbs && dma_mbs) ? (uint32_t)(((uint64_t)dma_mbs * 100u) / cpu_mbs) : 0;
        printf("DMA:CPU_BASE n=%u cyc=%u mbs=%u.%02u\r\n", (unsigned)NBASE,
               (unsigned)cpu_cyc, (unsigned)(cpu_mbs / 100u), (unsigned)(cpu_mbs % 100u));
        printf("DMA:SPEEDUP t3=%u.%02ux\r\n", (unsigned)(sp / 100u), (unsigned)(sp % 100u));
    }
    (void)sink; (void)okall;
    printf("DMA:PASS_ALL\r\n");
    for (;;)
        ;
}
