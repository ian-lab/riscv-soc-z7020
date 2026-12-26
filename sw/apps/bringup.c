//============================================================================
// bringup.c - 板级上电自检（无串口版，全部通过 LED 表达）
//
// 循环两个阶段：
//   阶段 A「LED 校准」：先全亮，再依次只亮 led[0] → led[1] → led[2] → led[3]
//                      用来一次性确定丝印位置与 bit 的对应关系
//   阶段 B「结果」： 通过 = 0xA (bit1+bit3) 闪 3 次
//                    失败 = 只亮 bit(err-1) 闪 3 次，err 即失败用例编号
//
// 用例：1=GPIO 读回  2=RAM 读写/走位  3=ALU/M/D  4=定时器中断
//============================================================================
#include "soc.h"

#define TICKS_PER_MS 50000u          // 50 MHz，1 tick = 20 ns

static void delay_ms(uint32_t ms)
{
    uint64_t t0 = clint_mtime();
    uint64_t n  = (uint64_t)ms * TICKS_PER_MS;
    while ((clint_mtime() - t0) < n)
        ;
}

static void led(uint32_t v) { GPIO_LED = v & 0xFu; }

//----------------------------- 阶段 A：LED 校准 -----------------------------
static void calibrate(void)
{
    led(0xF);                 delay_ms(600);   // 全亮：确认 4 颗都好、极性正确
    led(0x0);                 delay_ms(300);

    for (int i = 0; i < 4; i++) {
        led(1u << i);         delay_ms(500);   // 只亮 led[i]
        led(0x0);             delay_ms(300);
    }
}

//----------------------------- 用例 1：GPIO -----------------------------
static int test_gpio(void)
{
    static const uint32_t pat[4] = { 0x5, 0xA, 0xF, 0x0 };
    for (int i = 0; i < 4; i++) {
        GPIO_LED = pat[i];
        if ((GPIO_LED & 0xFu) != pat[i])
            return 1;
    }
    return 0;
}

//----------------------------- 用例 2：RAM ------------------------------
static int test_ram(void)
{
    volatile uint32_t *p = (volatile uint32_t *)0x8000u;   // 代码之上的空闲区
    const uint32_t n = 64;

    for (uint32_t i = 0; i < n; i++)
        p[i] = 0xA5A50000u | i;
    for (uint32_t i = 0; i < n; i++)
        if (p[i] != (0xA5A50000u | i))
            return 2;

    // 走位：验证字节选通/写掩码
    for (int i = 0; i < 4; i++) {
        p[0] = 0xFFFFFFFFu;
        p[0] &= ~(0xFFu << (8 * i));
        if (p[0] != (0xFFFFFFFFu & ~(0xFFu << (8 * i))))
            return 2;
    }
    // 单字节写
    p[1] = 0x00000000u;
    ((volatile uint8_t *)&p[1])[2] = 0x5A;
    if (p[1] != 0x005A0000u)
        return 2;
    return 0;
}

//----------------------------- 用例 3：ALU / M 扩展 -----------------------------
static int test_alu(void)
{
    volatile int32_t  a = -7,  b = 3;
    volatile int32_t  c = 1234, d = -567;
    volatile uint32_t e = 0xDEADBEEFu;

    if (a / b != -2)   return 3;     // 除法向零截断
    if (a % b != -1)   return 3;
    if (a * b != -21)  return 3;
    if (c * d != -699678) return 3;

    if ((e >> 7)  != (e / 128u)) return 3;
    if ((e << 3)  != (e * 8u))   return 3;
    if ((e & 0xFFu) != 0xEFu)    return 3;
    if ((e ^ 0xFFFFFFFFu) != 0x21524110u) return 3;

    volatile int32_t s = -1;
    if ((uint32_t)s != 0xFFFFFFFFu) return 3;   // 符号扩展
    return 0;
}

//----------------------------- 用例 4：定时器中断 -----------------------------
static volatile int timer_hit = 0;
static void on_timer(void) { timer_hit = 1; }

static int test_timer(void)
{
    timer_set_hook(on_timer);
    mie_write(0x80);                       // MTIE
    timer_hit = 0;
    clint_set_cmp(clint_mtime() + 20000u); // 约 0.4 ms
    irq_enable();

    uint32_t guard = 0;
    while (!timer_hit && guard < 5000000u)
        guard++;
    irq_disable();

    return timer_hit ? 0 : 4;
}

//----------------------------- 结果闪灯 -----------------------------
static void blink3(uint32_t v)
{
    for (int k = 0; k < 3; k++) {
        led(v);  delay_ms(350);
        led(0);  delay_ms(250);
    }
}

int main(void)
{
    int err;

    err = test_gpio();
    if (!err) err = test_ram();
    if (!err) err = test_alu();
    if (!err) err = test_timer();

    led(0);

    // 先跑一次校准，让观察者立刻看到映射；之后每次循环都重复
    for (;;) {
        calibrate();
        delay_ms(500);

        if (err == 0)
            blink3(0xA);                   // 全部通过
        else
            blink3(1u << (err - 1));       // 失败：亮出用例号

        delay_ms(1200);                    // 阶段间隔，便于分辨
    }
}
