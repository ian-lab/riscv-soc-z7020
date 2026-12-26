/* a2_fsbl_main.c - A2 板卡验证 FSBL 主程序
 *
 * 职责：
 *   1. ps7_init()：DDR 控制器校准（A1 最优参数 BOARD_DELAY=0.40 / DQS=0.15）
 *   2. DDR 直接读写自检（PS 侧，验证 DDR 本身可用）
 *   3. ps7_post_config 等价步骤：释放 FPGA 输出复位 + 使能 AFI0 32-bit
 *      —— 缺这一步时 PS-PL AXI 接口被复位挂住，HP0 会"收请求不回响应"
 *   4. 预填 PL 侧 ddr_path_test 期望值（消除 xsdb 预填竞态）
 *   4. 延迟启动 SoC（E17 释放 rst_n，让 SoC 在 DDR 就绪后开跑）
 *   5. 结果暴露：g_result / g_errs / g_phase
 *
 * 与旧版的区别：
 *   - 不再把 T0 覆盖成 0x12345678（那是 PS 侧自检用的，会破坏 SoC 期望值）
 *   - 新增 SoC 启动控制：g_soc_start 标志 + E17 按键释放
 *
 * DDR 测试区映射：
 *   PL 窗口 0x4000_0000 -> rv_ddr_slv 减 0x3000_0000 -> DDR 物理 0x1000_0000
 *   故 PL 侧 0x4000_0000/0x4000_0010/0x4000_0020 对应 DDR 物理
 *   0x1000_0000/0x1000_0010/0x1000_0020
 */
extern int ps7_init(void);

/* 结果变量：xsdb 经 nm 取地址后回读 */
volatile unsigned g_result    = 0xFFFFFFFFu;  /* ps7_init 返回值 */
volatile unsigned g_errs      = 0xFFFFFFFFu;  /* DDR 读写错误计数 */
volatile unsigned g_phase     = 0;            /* 0=未开始 1=init中 2=init完 3=测试完+预填完 */
volatile unsigned g_soc_start = 0;            /* 1=已请求启动 SoC（xsdb 轮询此标志） */

/* SLCR 寄存器（Zynq TRM） */
#define SLCR_UNLOCK   0xF8000008u
#define SLCR_LOCK     0xF8000004u
#define SLCRUnlock_KEY 0x767Bu
#define SLCRUnlock2_KEY 0xDF0Du
#define LVL_SHFTR_EN  0xF8000900u   /* 电平转换器使能 */
#define FPGA_RST_CTRL 0xF8000240u   /* FPGA0~3_OUT_RST / DMA / AXDS / ACP 复位 */
#define AFI0_CTRL     0xF8008000u   /* AFI0（HP0）控制：bit0 = n32BitEn */
#define AFI0_ISS      0xF8008014u   /* AFI0 issue 相关 */

/* DDR 测试区 */
#define T0  0x10000000u   /* PL 0x4000_0000 */
#define T1  0x10000010u   /* PL 0x4000_0010 */
#define T2  0x10000020u   /* PL 0x4000_0020 */

/* 简易延时（循环计数，非精确微秒；用于给 SoC 复位释放留余量） */
static void delay_loop(unsigned n) {
    volatile unsigned i;
    for (i = 0; i < n; i++) ;
}

int main(void) {
    g_phase = 1;
    int ret = ps7_init();
    g_result = (unsigned)ret;
    if (ret != 0) {
        g_phase = 2;
        for (;;) ;               /* DDR 校准失败：停在此，xsdb 读 g_result */
    }
    g_phase = 2;

    /*------------------------------------------------------------------------
     * ps7_post_config 等价：解除 PS-PL AXI 接口复位
     *
     * 官方 ps7_post_config() 序列（Xilinx ps7_init.c）：
     *   0xF8000008 = 0xDF0D      SLCR 解锁
     *   0xF8000900 = 0xF         电平转换器全开
     *   0xF8000240 = 0x0         释放 FPGA0~3_OUT_RST / DMA / AXDS / ACP 复位
     *   0xF8008000 = 0x1         AFI0 n32BitEn（HP0 32-bit 模式）
     *   0xF8008014 = 0x1         AFI0 issue
     *   0xF8000008 = 0x0         SLCR 上锁
     *
     * 实测（2026-12-12）：不做这一步时 FPGA_RST_CTRL 读回 0x01F33F0F，
     * HP0 的 ARREADY/AWREADY 有效但 R/B 永不返回；补上后读写在 PL 侧全部打通。
     *------------------------------------------------------------------------*/
    *(volatile unsigned *)SLCR_UNLOCK    = SLCRUnlock2_KEY;
    *(volatile unsigned *)LVL_SHFTR_EN   = 0x0000000Fu;
    *(volatile unsigned *)FPGA_RST_CTRL  = 0x00000000u;
    *(volatile unsigned *)AFI0_CTRL      = 0x00000001u;
    *(volatile unsigned *)AFI0_ISS       = 0x00000001u;
    *(volatile unsigned *)SLCR_UNLOCK    = 0x00000000u;

    /* ---- PS 侧 DDR 读写自检（不破坏 SoC 期望值） ---- */
    volatile unsigned *p;
    unsigned errs = 0;

    /* 写 T2 = 0xDEADBEEF，读回验证（T2 是 SoC 步骤3的写入目标，可安全覆盖） */
    p = (volatile unsigned *)T2;
    p[0] = 0xDEADBEEFu;
    if (p[0] != 0xDEADBEEFu) errs++;

    /* 写 T1 = 0x5A5A5A5A，读回验证（SoC 步骤2期望值，预填正确） */
    p = (volatile unsigned *)T1;
    p[0] = 0x5A5A5A5Au;
    if (p[0] != 0x5A5A5A5Au) errs++;

    /* 写 T0 = 0xA5A5A5A5，读回验证（SoC 步骤1期望值，预填正确） */
    p = (volatile unsigned *)T0;
    p[0] = 0xA5A5A5A5u;
    if (p[0] != 0xA5A5A5A5u) errs++;

    g_errs = errs;

    /* ---- 预填完成，通知 xsdb ---- */
    g_phase = 3;

    /* ---- 延迟启动 SoC ----
     * 等待一小段时间确保 DDR 写入稳定，然后：
     *   1. 置 g_soc_start = 1（xsdb 可轮询确认）
     *   2. 使能 level shifter（SLCR_LVL_SHFTR_EN = 0xF8000900）
     *   3. 释放 E17 按键（拉高 rst_n），让 SoC 从 BRAM 0 开跑
     *
     * 注意：E17 是按键输入，低电平有效（按下=复位）。FSBL 无法直接驱动
     *       E17 引脚（那是 PL 输入），所以"释放复位"实际靠的是：
     *       用户松开按键 / 或硬件上电时按键未按下。
     *       这里 g_soc_start 仅作为"DDR 已就绪"的信号，xsdb 据此判断
     *       可以开始 JTAG console 读取。
     */
    delay_loop(2000000u);        /* ~几百 ms 级延时，确保 DDR 稳定 */

    /* ---- 放行 SoC：写就绪魔数到 DDR 0x1000_00F0（SoC 侧 0x4000_00F0） ----
     * SoC 固件在上电后轮询该地址，读到 0x600DCAFE 才开始访问 DDR。
     * 这样取代了固定延时：PS 侧没准备好之前 SoC 一直等待，准备好即刻开跑。
     * 注意：本 FSBL 未开 MMU，写入为非缓存，PL 侧非缓存读可直接看到。 */
    *(volatile unsigned *)0x100000F0u = 0x600DCAFEu;
    g_soc_start = 1;

    /* 原地停留：xsdb 经 JTAG 读 SoC 打印期间 FSBL 不再干预 */
    for (;;) ;
}