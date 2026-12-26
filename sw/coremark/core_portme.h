/*
 * core_portme.h - CoreMark 移植层：RISC-V RV32IM SoC on MicroZus-20
 *
 * 平台特性：
 *   - RV32IM，无 F 扩展。HAS_FLOAT=1 仅为“报告与排分”服务，
 *     使用 libgcc 的软浮点例程；计时基准与测分循环内不含任何浮点。
 *   - 计时源：CLINT mtime，1 tick = 1 个 CPU 周期，50 MHz。
 *   - 内存：64 KB 片上 BRAM，无 malloc，使用 MEM_STATIC。
 *   - 输出：UART 115200 8N1，printf 为仓库内自带的极简实现。
 */
#ifndef CORE_PORTME_H
#define CORE_PORTME_H

#include <stddef.h>

/*--------------------------------------------------------------------
 * 平台能力
 *------------------------------------------------------------------*/
#ifndef HAS_FLOAT
#define HAS_FLOAT   1          /* 软浮点，仅用于报告 */
#endif
#ifndef HAS_TIME_H
#define HAS_TIME_H  0
#endif
#ifndef USE_CLOCK
#define USE_CLOCK   0
#endif
#ifndef HAS_STDIO
#define HAS_STDIO   0
#endif
#ifndef HAS_PRINTF
#define HAS_PRINTF  1
#endif

/*--------------------------------------------------------------------
 * 编译器与内存标识（会原样打印到结果里，便于复现）
 *------------------------------------------------------------------*/
#ifndef COMPILER_VERSION
#ifdef __GNUC__
#define COMPILER_VERSION "GCC " __VERSION__
#else
#define COMPILER_VERSION "unknown"
#endif
#endif

#define FLAGS_STR        "-O2 -march=rv32im_zicsr -mabi=ilp32"
#ifndef COMPILER_FLAGS
#define COMPILER_FLAGS   FLAGS_STR
#endif
#ifndef MEM_LOCATION
#define MEM_LOCATION     "STATIC"
#endif

/*--------------------------------------------------------------------
 * 数据宽度：与目标 ABI 精确对应（ilp32）
 *------------------------------------------------------------------*/
typedef signed short   ee_s16;
typedef unsigned short ee_u16;
typedef signed int     ee_s32;
typedef double         ee_f32;
typedef unsigned char  ee_u8;
typedef unsigned int   ee_u32;
typedef ee_u32         ee_ptr_int;    /* 指针宽度，32 位 */
typedef size_t         ee_size_t;

#ifndef NULL
#define NULL ((void *)0)
#endif

/* 把任意指针向上对齐到 4 字节（Matrix 算法要求输入块 4 字节对齐） */
#define align_mem(x) (void *)(4 + (((ee_ptr_int)(x) - 1) & ~3))

/*--------------------------------------------------------------------
 * 计时
 *------------------------------------------------------------------*/
#define CORETIMETYPE   ee_u32
typedef ee_u32 CORE_TICKS;

/* mtime 每周期 +1，CPU 50 MHz → 每秒 50e6 tick */
#define EE_TICKS_PER_SEC   50000000u

/*--------------------------------------------------------------------
 * 运行配置
 *------------------------------------------------------------------*/
#ifndef SEED_METHOD
#define SEED_METHOD   SEED_VOLATILE
#endif
#ifndef MEM_METHOD
#define MEM_METHOD    MEM_STATIC     /* 用静态数组，避免 malloc */
#endif
#ifndef MULTITHREAD
#define MULTITHREAD   1
#define USE_PTHREAD   0
#define USE_FORK      0
#define USE_SOCKET    0
#endif
#ifndef MAIN_HAS_NOARGC
#define MAIN_HAS_NOARGC   1          /* 没有 argc/argv */
#endif
#ifndef MAIN_HAS_NORETURN
#define MAIN_HAS_NORETURN 0
#endif

/* 迭代次数：仿真用 1（约数百万周期），上板用几百次以满足“≥10 秒”规则 */
#ifndef ITERATIONS
#define ITERATIONS    1
#endif

extern ee_u32 default_num_contexts;

typedef struct CORE_PORTABLE_S
{
    ee_u8 portable_id;
} core_portable;

void portable_init(core_portable *p, int *argc, char *argv[]);
void portable_fini(core_portable *p);

#if !defined(PROFILE_RUN) && !defined(PERFORMANCE_RUN) \
    && !defined(VALIDATION_RUN)
#if (TOTAL_DATA_SIZE == 1200)
#define PROFILE_RUN 1
#elif (TOTAL_DATA_SIZE == 2000)
#define PERFORMANCE_RUN 1
#else
#define VALIDATION_RUN 1
#endif
#endif

int printf(const char *fmt, ...);

#endif /* CORE_PORTME_H */
