//============================================================================
// irq_demo.c - P9 中断聚合器（rv_irq_agg，PLIC-lite）固件演示 T1-T5
//             （docs/P9_IRQ_PLAN.md §6；载波 bit 构建属 Phase 3）
//
// 测试序列与环境自适应：
//   T1 UART RX echo 中断——PC 侧经 <COM_PORT> 发激励字节，hook 收后回显；
//      仿真 tb_soc 于 100us 自动发 'K'（rx_valid 粘滞保持，使能前后不丢）。
//   T2 DMA 完成中断——BRAM->DDR 256B done 中断 vs 轮询对比（T2b）。本步同时充当
//      DDR 可用性探针：无 DDR 环境（仿真 DDR_EN=0）GO 立即 err_code=5，T2/T3b
//      走 SKIP 语义，且此后绝不触碰 0x4xxx_xxxx 窗口——该窗口仿真译码到 misc
//      DECERR，cache FSM 若对"脏行"回写会挂在 tb_soc 绑死的 DDR 端口上。
//   T3 DMA 错误中断——T3a 非法 DIR 编码 -> err_code=6（两环境一致，校验优先级
//      最高）；T3b 未对齐 SRC -> 板级 err_code=1 / 仿真 err_code=5（rv_dma
//      v_code 优先级：DIR > DDR_EN > 对齐/零长 > 区域 > 魔数页）。
//   T4 cache 维护完成中断——板级先 CPU 写 DDR scratch 造脏行再 FLUSH|INVALIDATE；
//      仿真空 cache 裸触发（扫描零 valid 行，无 DDR 流量）。注意 0x54 写事务本身
//      等待扫描完成（P3-1 语义），trap 在 store 退休后立即到达——验证的是
//      "done 沿锁存 -> 聚合 -> 分发"链路，不是异步预告。
//   T5 GPIO 按键边沿计数中断——物理按键仅板级存在；仿真无键跳变，短窗快进
//      SKIP_NO_KEY（ddr_ok=0 时窗口取 2ms，保仿真总时长低于 tb_soc 默认 40ms
//      超时——打印已按此预算裁剪，全跑 UART 流量 ~190 字节）。板级验收编排应
//      在窗口内提示按键；-DIREQ_DEMO_REQUIRE_KEY 把超时转为 FAIL（严格模式）。
//      板级载波变体：-DIRQ_DEMO_BOARD_GATE 启用开机魔数门控（失败 id=10），防校准前
//      访问未初始化 DDR 经 AXI 挂死整核；默认构建（仿真/回归）不定义该宏，保持快探原行为。

//
// 纪律：每测试独立开自己的源位，用毕 W1C pending 并关 enable（防跨测试串扰）；
//      旗标清零与 hook 注册必须先于开 enable——刺激可能早于使能到达（rx_valid
//      粘滞＋聚合器 pending 无条件锁存），先开后清会吞事件（首版仿真踩坑实录）；
//      失败 GO 不升 busy 且清陈旧 done（rv_dma done_clear_on_go），每次事件读
//      一次 STATUS 即可判读；hook 处于陷阱上下文，一律最小实现（无 printf）。
//============================================================================
#include "soc.h"

// ---------------- DMA 寄存器窗口（布局同 dma_demo.c，见 rv_dma.v 头注释） ----------------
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
#define DMA_GO_BIT        (1u << 2)    /* CTRL 值 4 = bit2（go_pulse 看 reg_wdata[2]） */

#define ST_BUSY   1u
#define ST_DONE   2u
#define ST_ERR    4u

static inline uint32_t dma_rd(uint32_t off) { return *(volatile uint32_t *)(DMA_BASE + off); }
static inline void dma_wr(uint32_t off, uint32_t v) { *(volatile uint32_t *)(DMA_BASE + off) = v; }

// ---------------- scratch 布局（避开魔数页 0x4000_0xxx；镜像不得侵入 BRAM scratch） ----------------
#define XFER_LEN     256u
#define WORDS        (XFER_LEN / 4u)
#define BRAM_SRC     0x00006000u       /* 图案源（BRAM 不经 D-cache，填充分 flush） */
#define DDR_SCR_A    0x40004000u       /* T2a 目的 [A, A+256) */
#define DDR_SCR_B    0x40004400u       /* T2b 轮询对比目的 */
#define DDR_SCR_C    0x40008000u       /* T4 脏行图案 / T3b 合法目的 */
#define TICKS_PER_S  50000000u         /* mtime @ 50MHz */

extern char _end[];                    /* link.ld 符号：应用镜像末尾 */

// ---------------- 事件旗标（hook 在陷阱上下文写，main 读） ----------------
static volatile uint32_t f_uart_cnt;
static volatile uint32_t f_uart_char;
static volatile uint32_t f_dma_evt;
static volatile uint32_t f_dma_st;
static volatile uint32_t f_cache_done;
static volatile uint32_t f_gpio_cnt;
static int ddr_ok;                     /* T2 探针结果：1=DDR 可用（板级） 0=无 DDR 环境（仿真） */

// ---------------- 中断 hook（陷阱上下文：最小实现，无 printf） ----------------
static void hook_uart(void)
{
    char c = (char)(UART_RX & 0xFFu);
    (void)UART_STAT;                   /* 读状态清 rx_valid，防同拍重设 */
    f_uart_char = (uint32_t)(unsigned char)c;
    f_uart_cnt++;
    uart_putc(c);                      /* echo：TX 忙等 ~87us/字节 @115200，陷阱内可接受 */
}

static void hook_dma(void)
{
    f_dma_st  = dma_rd(DMA_O_STATUS);
    f_dma_evt++;
}

static void hook_cache(void)
{
    f_cache_done = 1;
}

static void hook_gpio(void)
{
    f_gpio_cnt++;
}

// ---------------- 工具 ----------------
static uint32_t mk_pat(uint32_t i, uint32_t salt)
{
    return 0xA5A50000u ^ (i * 2654435761u) ^ (salt * 40503u);
}

static void fill_pattern(volatile uint32_t *p, uint32_t salt)
{
    uint32_t i;
    for (i = 0; i < WORDS; i++)
        p[i] = mk_pat(i, salt);
}

// 逐字校验，返回失配数（只打印第 1 个，控制 UART 流量）
static uint32_t check_words(const volatile uint32_t *p, uint32_t salt, const char *tag)
{
    uint32_t i, bad = 0;
    for (i = 0; i < WORDS; i++) {
        uint32_t got = p[i];
        if (got != mk_pat(i, salt)) {
            if (bad == 0)
                printf("%s MISMATCH i=%u got=%08x exp=%08x\r\n", tag, (unsigned)i,
                       (unsigned)got, (unsigned)mk_pat(i, salt));
            bad++;
        }
    }
    return bad;
}

static void check(int cond, int id, const char *tag)
{
    if (!cond) {
        printf("IRQ_DEMO:FAIL %s id=%d\r\n", tag, id);
        soc_exit(id);
    }
}

// DMA 编程纪律同 tb_dma.v/dma_demo.c：先 SRC/DST/LEN，DIR 与 GO 分拍
// （go_pulse 当拍用 dir_q 寄存值校验，DIR+GO 同拍会按旧方向判）
static void dma_prog(uint32_t dir, uint32_t src, uint32_t dst, uint32_t len)
{
    dma_wr(DMA_O_SRC, src);
    dma_wr(DMA_O_DST, dst);
    dma_wr(DMA_O_LEN, len);
    dma_wr(DMA_O_CTRL, dir);
    __asm__ volatile ("fence w, w" ::: "memory");
    dma_wr(DMA_O_CTRL, dir | DMA_GO_BIT);
    __asm__ volatile ("fence rw, rw" ::: "memory");
}

// 轮询等待（T2b 对比组）：busy 上升护栏 -> done/err 或墙钟上限；返回最后 STATUS
static uint32_t dma_poll_wait(uint32_t busy_guard_ms, uint32_t max_ms)
{
    uint32_t st = 0, t0;
    t0 = CLINT_MTIME_LO;
    for (;;) {
        st = dma_rd(DMA_O_STATUS);
        if (st & ST_BUSY)
            break;
        if ((uint32_t)(CLINT_MTIME_LO - t0) >= busy_guard_ms * (TICKS_PER_S / 1000u))
            return st;
    }
    t0 = CLINT_MTIME_LO;
    for (;;) {
        st = dma_rd(DMA_O_STATUS);
        if (!(st & ST_BUSY) && (st & (ST_DONE | ST_ERR)))
            break;
        if ((uint32_t)(CLINT_MTIME_LO - t0) >= max_ms * (TICKS_PER_S / 1000u))
            break;
    }
    return st;
}

// 等 hook 事件计数达标；到时限返回实际计数
static uint32_t wait_evt(volatile uint32_t *cnt, uint32_t want, uint32_t timeout_ms)
{
    uint32_t t0 = CLINT_MTIME_LO;
    while (*cnt < want) {
        if ((uint32_t)(CLINT_MTIME_LO - t0) >= timeout_ms * (TICKS_PER_S / 1000u))
            break;
    }
    return *cnt;
}
#ifdef IRQ_DEMO_BOARD_GATE
// 板级门控计时：mtime 忙等（mb_handshake.c delay_sec 同形，mtime @ 50MHz）
static void delay_sec(uint32_t s)
{
    uint32_t t0 = CLINT_MTIME_LO;
    uint32_t span = s * TICKS_PER_S;
    while ((uint32_t)(CLINT_MTIME_LO - t0) < span)
        ;
}
#endif


int main(void)
{
    uint32_t st, code, cyc_a = 0, cyc_b = 0, bad;
    uint32_t t1_cnt, t5_cnt, t4_st;
    const char *t2s = "S", *t5s = "S";

    printf("\r\n=== P9 IRQ demo ===\r\n");
    printf("build: %s %s\r\n", __DATE__, __TIME__);

#ifdef IRQ_DEMO_BOARD_GATE
    /* 板级门控：FSBL DDR 校准魔数（dma_demo/mb_coremark_gate 同款纪律：60x1s 窗口，
     * 失败大声退出）。校准前任何 0x4xxx_xxxx 访问可能经 AXI 挂死整核（AGENTS 风险项）；
     * 仿真构建不定义该宏，保持快探原行为（tb_soc 40ms 预算）。 */
    {
        uint32_t mv = 0;
        int gi;
        for (gi = 0; gi < 60; gi++) {
            mv = *(volatile uint32_t *)0x400000F0u;
            if (mv == 0x600DCAFEu) break;
            delay_sec(1);
        }
        if (mv != 0x600DCAFEu)
        {
            printf("IRQ_DEMO:FAIL GATE id=10\r\n");
            soc_exit(10);
        }
        printf("IRQ_DEMO:MAGIC_OK\r\n");
    }
#endif

    /* 布局自检：镜像不得侵入 BRAM scratch 窗 */
    check((uint32_t)&_end + 0x100u <= BRAM_SRC, 9, "LAYOUT");

    /* 聚合器身份：ID 读回证明通路真实（MB_ID_VALUE 同款纪律） */
    check(IRQ_AGG_ID == 0x49414731u, 1, "IAG_ID");

    /* 干净起点：清全部 pending（含开机 GPIO 同步链 settle 边沿）、使能归零 */
    IRQ_AGG_PENDING = 0xFFFFFFFFu;
    IRQ_AGG_ENABLE  = 0u;

    mie_write(1u << 11);                 /* MEIE */
    irq_enable();                        /* mstatus.MIE */

    // ---- T1 UART RX echo 中断 ----
    // 顺序纪律：旗标清零、hook 注册在前，开 enable 在后（粘滞事件先于使能到达时
    // 开 enable 即 trap；若其后才清零旗标会把已发生的事件吞掉）
    f_uart_cnt = 0;
    f_uart_char = 0;
    irq_hook_set(IRQ_SRC_UART_RX, hook_uart);
    UART_CTRL = 1u;                      /* rx_irq_en（设备级） */
    IRQ_AGG_ENABLE = IRQ_BIT(IRQ_SRC_UART_RX);
    t1_cnt = wait_evt(&f_uart_cnt, 1, 2000);
    UART_CTRL = 0u;                      /* 关设备级使能，防杂散字节再挂起 */
    IRQ_AGG_ENABLE = 0u;
    IRQ_AGG_PENDING = IRQ_BIT(IRQ_SRC_UART_RX);   /* W1C */
    check(t1_cnt >= 1, 2, "T1_UART");
    printf("T1 F c=%02x n=%u\r\n", (unsigned)f_uart_char, (unsigned)f_uart_cnt);

    // ---- T2 DMA 完成中断（兼 DDR 可用性探针） ----
    f_dma_evt = 0;
    f_dma_st = 0;
    irq_hook_set(IRQ_SRC_DMA, hook_dma);
    IRQ_AGG_ENABLE = IRQ_BIT(IRQ_SRC_DMA);
    fill_pattern((volatile uint32_t *)BRAM_SRC, 0x11u);
    dma_prog(DMA_DIR_BRAM_DDR, BRAM_SRC, DDR_SCR_A, XFER_LEN);
    wait_evt(&f_dma_evt, 1, 500);
    st = f_dma_st;
    IRQ_AGG_ENABLE = 0u;
    IRQ_AGG_PENDING = IRQ_BIT(IRQ_SRC_DMA);
    if ((st & (ST_ERR | ST_DONE)) == ST_ERR && ((st >> 4) & 0xFu) == 5u) {
        ddr_ok = 0;
        printf("T2 SKIP noddr e=5\r\n");
    } else if (st & ST_DONE) {
        ddr_ok = 1;
        check(dma_rd(DMA_O_BYTES_DONE) == XFER_LEN, 3, "T2A_BYTES");
        soc_dcache_invalidate();         /* DMA 写了 DDR，CPU 读前先弃陈旧行 */
        bad = check_words((const volatile uint32_t *)DDR_SCR_A, 0x11u, "T2A");
        check(bad == 0, 3, "T2A_DATA");
        cyc_a = dma_rd(DMA_O_CYCLES);
        t2s = "F";
        printf("T2a F cyc=%u b=%u\r\n", (unsigned)cyc_a, (unsigned)XFER_LEN);

        // T2b 轮询对比组：中断源已关，同参数走 DDR_SCR_B，纯轮询等待
        fill_pattern((volatile uint32_t *)BRAM_SRC, 0x22u);
        dma_prog(DMA_DIR_BRAM_DDR, BRAM_SRC, DDR_SCR_B, XFER_LEN);
        st = dma_poll_wait(100, 2000);
        check((st & (ST_DONE | ST_ERR)) == ST_DONE
              && dma_rd(DMA_O_BYTES_DONE) == XFER_LEN, 4, "T2B_XFER");
        soc_dcache_invalidate();
        bad = check_words((const volatile uint32_t *)DDR_SCR_B, 0x22u, "T2B");
        check(bad == 0, 4, "T2B_DATA");
        cyc_b = dma_rd(DMA_O_CYCLES);
        printf("T2b P cyc=%u ok\r\n", (unsigned)cyc_b);
    } else {
        printf("IRQ_DEMO:FAIL T2 st=%08x evt=%u\r\n",
               (unsigned)st, (unsigned)f_dma_evt);
        soc_exit(3);
    }

    // ---- T3 DMA 错误中断 ----
    f_dma_evt = 0;
    IRQ_AGG_ENABLE = IRQ_BIT(IRQ_SRC_DMA);

    // T3a 非法 DIR 编码 -> code 6（校验优先级最高，两环境一致）
    dma_prog(3u, BRAM_SRC, DDR_SCR_A, 64u);
    wait_evt(&f_dma_evt, 1, 100);
    check(f_dma_evt >= 1, 5, "T3A_EVT");
    code = (f_dma_st >> 4) & 0xFu;
    check(code == 6u, 5, "T3A_CODE");
    printf("T3a F c=%u\r\n", (unsigned)code);

    // T3b 未对齐 SRC -> 板级 code 1 / 仿真 code 5（v_code 优先级所致）
    f_dma_evt = 0;
    dma_prog(DMA_DIR_BRAM_DDR, BRAM_SRC + 1u, DDR_SCR_C, 64u);
    wait_evt(&f_dma_evt, 1, 100);
    check(f_dma_evt >= 1, 6, "T3B_EVT");
    code = (f_dma_st >> 4) & 0xFu;
    check(code == (ddr_ok ? 1u : 5u), 6, "T3B_CODE");
    printf("T3b F c=%u %s\r\n", (unsigned)code, ddr_ok ? "brd" : "sim");

    IRQ_AGG_ENABLE = 0u;
    IRQ_AGG_PENDING = IRQ_BIT(IRQ_SRC_DMA);

    // ---- T4 cache 维护完成中断 ----
    irq_hook_set(IRQ_SRC_CACHE_MAINT, hook_cache);
    f_cache_done = 0;
    IRQ_AGG_ENABLE = IRQ_BIT(IRQ_SRC_CACHE_MAINT);
    if (ddr_ok)
        fill_pattern((volatile uint32_t *)DDR_SCR_C, 0x33u);   /* 造脏行 */
    SOC_DCACHE_MAINT_CMD = SOC_DCACHE_MAINT_FLUSH | SOC_DCACHE_MAINT_INVALIDATE;
    wait_evt(&f_cache_done, 1, 100);   /* store 退休即 trap，正常近乎零等待 */
    check(f_cache_done == 1, 7, "T4_IRQ");
    t4_st = soc_dcache_maint_status();
    check(t4_st == SOC_DCACHE_MAINT_DONE, 7, "T4_STATUS");
    if (ddr_ok) {
        bad = check_words((const volatile uint32_t *)DDR_SCR_C, 0x33u, "T4");
        check(bad == 0, 7, "T4_DATA");
    }
    printf("T4 F st=%x%s\r\n", (unsigned)t4_st, ddr_ok ? "" : " bare");
    IRQ_AGG_ENABLE = 0u;
    IRQ_AGG_PENDING = IRQ_BIT(IRQ_SRC_CACHE_MAINT);

    // ---- T5 GPIO 按键边沿计数中断 ----
    IRQ_AGG_PENDING = IRQ_BIT(IRQ_SRC_GPIO_EDGE);   /* 清开机 settle 边沿 */
    irq_hook_set(IRQ_SRC_GPIO_EDGE, hook_gpio);
    f_gpio_cnt = 0;
    IRQ_AGG_ENABLE = IRQ_BIT(IRQ_SRC_GPIO_EDGE);
    t5_cnt = wait_evt(&f_gpio_cnt, 1, ddr_ok ? 3000u : 2u);
    IRQ_AGG_ENABLE = 0u;
    IRQ_AGG_PENDING = IRQ_BIT(IRQ_SRC_GPIO_EDGE);
    if (t5_cnt >= 1) {
        t5s = "F";
        printf("T5 F n=%u\r\n", (unsigned)f_gpio_cnt);
    } else {
#ifdef IRQ_DEMO_REQUIRE_KEY
        printf("IRQ_DEMO:FAIL T5_NOKEY id=8\r\n");
        soc_exit(8);
#else
        printf("T5 SKIP nokey\r\n");
#endif
    }

    // ---- 收尾：全部关断，汇总 ----
    IRQ_AGG_ENABLE = 0u;
    IRQ_AGG_PENDING = 0xFFFFFFFFu;
    printf("SUM t1=F t2=%s t3=6/%u t4=F t5=%s\r\n", t2s,
           (unsigned)((f_dma_st >> 4) & 0xFu), t5s);
    printf("IRQ_DEMO:PASS_ALL\r\n");
    return 0;                            /* crt0 -> soc_exit(0)：仿真 PASS 出口 */
}
