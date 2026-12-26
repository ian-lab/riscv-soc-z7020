/*
 * core_portme.c - CoreMark 移植层：计时、种子、初始化
 *
 * 计时用 CLINT 的 mtime：硬件每周期自增 1，50 MHz → 20 ns/tick。
 * 这既能用于仿真（周期精确），也能用于上板（同一条代码路径）。
 */
#include "coremark.h"
#include "core_portme.h"
#include "soc.h"

/*--------------------------------------------------------------------
 * 种子：PERFORMANCE_RUN → seed1=seed2=0, seed3=0x66
 * 配合 TOTAL_DATA_SIZE=2000（每个算法 666 字节）得到 seedcrc=0xe9f5，
 * 即官方 “2K performance run”，其已知 CRC 为
 *   crclist 0xe714 / crcmatrix 0x1fd7 / crcstate 0x8e3a / crcfinal 0xe996
 *------------------------------------------------------------------*/
#if VALIDATION_RUN
volatile ee_s32 seed1_volatile = 0x3415;
volatile ee_s32 seed2_volatile = 0x3415;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PERFORMANCE_RUN
volatile ee_s32 seed1_volatile = 0x0;
volatile ee_s32 seed2_volatile = 0x0;
volatile ee_s32 seed3_volatile = 0x66;
#endif
#if PROFILE_RUN
volatile ee_s32 seed1_volatile = 0x8;
volatile ee_s32 seed2_volatile = 0x8;
volatile ee_s32 seed3_volatile = 0x8;
#endif
volatile ee_s32 seed4_volatile = ITERATIONS;
volatile ee_s32 seed5_volatile = 0;

/*--------------------------------------------------------------------
 * 时间基准
 *------------------------------------------------------------------*/
#define CLINT_BASE  0x10002000u
#define MTIME_LO    (*(volatile ee_u32 *)(CLINT_BASE + 0x00))
#define MTIME_HI    (*(volatile ee_u32 *)(CLINT_BASE + 0x04))

/* 32 位无符号时间戳；mtime 低 32 位在 50 MHz 下 85.9 秒回绕，
 * 单次运行远短于此，故直接截断即可。 */
CORETIMETYPE
barebones_clock(void)
{
    ee_u32 lo;
#if 0
    /* 若将来需要长时间运行，用下面的双读法取完整 64 位 */
    ee_u32 hi1, hi2;
    do { hi1 = MTIME_HI; lo = MTIME_LO; hi2 = MTIME_HI; } while (hi1 != hi2);
#else
    lo = MTIME_LO;
#endif
    return (CORETIMETYPE)lo;
}

#define GETMYTIME(_t)              (*_t = barebones_clock())
#define MYTIMEDIFF(fin, ini)       ((fin) - (ini))
#define TIMER_RES_DIVIDER          1
#define SAMPLE_TIME_IMPLEMENTATION 1
#define EE_TICKS_PER_SEC_          (EE_TICKS_PER_SEC / TIMER_RES_DIVIDER)

static CORETIMETYPE start_time_val, stop_time_val;

#ifdef COREMARK_PERF_COUNTERS
#define PCYC   (*(volatile ee_u32 *)0xF0000030u)
#define PINST  (*(volatile ee_u32 *)0xF0000034u)
#define PACC   (*(volatile ee_u32 *)0xF0000038u)
#define PWAIT  (*(volatile ee_u32 *)0xF000003Cu)
#define PHIT   (*(volatile ee_u32 *)0xF000004Cu)
#define PMISS  (*(volatile ee_u32 *)0xF0000050u)
static ee_u32 pc_m0, pc_i0, pc_a0, pc_w0;
static ee_u32 pc_m1, pc_i1, pc_a1, pc_w1;
/* hit/miss 同样取窗口增量（原为绝对值打印；冷启动下两者数值相同，统一口径
 * 避免热复位/多次运行场景误读。2026-12-13 review F10） */
static ee_u32 pc_h0, pc_s0, pc_h1, pc_s1;
#endif

/* 性能剖析窗口在 0xF000_002C（misc_slv A_PROF2），与 0xF000_0008 板级软复位分离。
 * 两次写都在 CoreMark 计时窗口之外，不影响测得的 tick。
 * COREMARK_NO_PROF_WINDOW 仍保留为“完全关闭 profiling 写”的开关。 */
#define PROF_REG    (*(volatile ee_u32 *)0xF000002Cu)

void
start_time(void)
{
#ifdef COREMARK_PERF_COUNTERS
    pc_m0 = PCYC; pc_i0 = PINST; pc_a0 = PACC; pc_w0 = PWAIT;
    pc_h0 = PHIT; pc_s0 = PMISS;
#endif
    GETMYTIME(&start_time_val);
#ifndef COREMARK_NO_PROF_WINDOW
    PROF_REG = 1;
#endif
}

void
stop_time(void)
{
#ifndef COREMARK_NO_PROF_WINDOW
    PROF_REG = 0;
#endif
    GETMYTIME(&stop_time_val);
#ifdef COREMARK_PERF_COUNTERS
    pc_m1 = PCYC; pc_i1 = PINST; pc_a1 = PACC; pc_w1 = PWAIT;
    pc_h1 = PHIT; pc_s1 = PMISS;
#endif
}

CORE_TICKS
get_time(void)
{
    return (CORE_TICKS)(MYTIMEDIFF(stop_time_val, start_time_val));
}

secs_ret
time_in_secs(CORE_TICKS ticks)
{
    return ((secs_ret)ticks) / (secs_ret)EE_TICKS_PER_SEC_;
}

ee_u32 default_num_contexts = 1;

/*--------------------------------------------------------------------
 * 初始化：检查 ABI 宽度假设
 *------------------------------------------------------------------*/
void
portable_init(core_portable *p, int *argc, char *argv[])
{
    (void)argc;
    (void)argv;

#ifdef A3_DDR_DATA
    /* A3 阶段标记走真实 PL UART，避免依赖 JTAG DBG_TX。 */
    volatile ee_u32 magic_v;
    uart_puts("A3:PORTABLE_INIT\r\n");
    uart_puts("A3:MAGIC_WAIT\r\n");
    magic_v = *(volatile ee_u32 *)0x400000F0u;
    /* A3: 数据在 DDR，必须等 PS 侧 FSBL 完成 DDR 校准 + ps7_post_config +
     * 预填后再开跑。等待地址与 ddr_path_test.S 一致（SoC 0x4000_00F0，
     * 物理 0x1000_00F0）。post_config 之前的读会走从口超时返回 0，
     * 循环重试即可；魔数出现即毫秒级放行，无固定等待。
     * 基线构建不定义 A3_DDR_DATA，此处完全不参与，行为与 A2 一致。 */
    while (magic_v != 0x600DCAFEu) {
        magic_v = *(volatile ee_u32 *)0x400000F0u;
    }
    uart_puts("A3:MAGIC_OK\r\n");
#endif

    if (sizeof(ee_ptr_int) != sizeof(ee_u8 *))
        ee_printf("ERROR! ee_ptr_int does not hold a pointer!\n");
    if (sizeof(ee_u32) != 4)
        ee_printf("ERROR! ee_u32 is not 32b!\n");
    if (sizeof(ee_s16) != 2)
        ee_printf("ERROR! ee_s16 is not 16b!\n");

    p->portable_id = 1;
#ifdef A3_DDR_DATA
    uart_puts("A3:PORTABLE_READY\r\n");
#endif
}

void
portable_fini(core_portable *p)
{
#ifdef A3_DDR_DATA
    uart_puts("A3:PORTABLE_FINI\r\n");
#endif
#ifdef COREMARK_PERF_COUNTERS
    printf("PERF cyc=%u inst=%u acc=%u wait=%u hit=%u miss=%u\r\n",
           (unsigned)(pc_m1 - pc_m0), (unsigned)(pc_i1 - pc_i0),
           (unsigned)(pc_a1 - pc_a0), (unsigned)(pc_w1 - pc_w0),
           (unsigned)(pc_h1 - pc_h0), (unsigned)(pc_s1 - pc_s0));
#endif
    p->portable_id = 0;
}
