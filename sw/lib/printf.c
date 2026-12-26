//============================================================================
// printf.c - 极简 printf
//   支持：%c %s %d %u %x %X %p %f %%  以及 0 填充 / 宽度 / .精度 / l 长度修饰
//   %f 走 libgcc 软浮点（RV32IM 无 F 扩展），仅用于报告类输出。
//============================================================================
#include <stdarg.h>
#include "soc.h"

static int out_padded(uint32_t v, uint32_t base, int upper,
                      int width, char pad, int zero_pad)
{
    char buf[33];
    int  n = 0, w = 0;
    const char *dig = upper ? "0123456789ABCDEF" : "0123456789abcdef";

    if (v == 0) {
        buf[n++] = '0';
    } else {
        while (v) {
            buf[n++] = dig[v % base];
            v /= base;
        }
    }

    for (int i = n; i < width; i++, w++)
        uart_putc(zero_pad ? pad : ' ');

    while (n) {
        uart_putc(buf[--n]);
        w++;
    }
    return w;
}

// 定点浮点输出：整数部分 + 指定小数位
static int out_float(double v, int prec)
{
    int w = 0;

    if (v < 0.0) {
        uart_putc('-');
        w++;
        v = -v;
    }

    // 超出 32 位整数可表示范围时不做正经处理（本平台用不到）
    if (v >= 4294967040.0) {
        uart_puts("ovf");
        return w + 3;
    }

    uint32_t ip = (uint32_t)v;
    w += out_padded(ip, 10, 0, 0, '0', 0);

    if (prec > 0) {
        uart_putc('.');
        w++;
        double frac = v - (double)ip;
        for (int i = 0; i < prec; i++) {
            frac *= 10.0;
            int d = (int)frac;
            if (d > 9) d = 9;
            if (d < 0) d = 0;
            uart_putc((char)('0' + d));
            w++;
            frac -= (double)d;
        }
    }
    return w;
}

int printf(const char *fmt, ...)
{
    va_list ap;
    int     total = 0;

    va_start(ap, fmt);

    for (const char *p = fmt; *p; p++) {
        if (*p != '%') {
            uart_putc(*p);
            total++;
            continue;
        }

        p++;
        if (*p == '\0')
            break;

        int zero_pad = 0, width = 0, prec = -1;

        if (*p == '0') {
            zero_pad = 1;
            p++;
        }
        while (*p >= '0' && *p <= '9') {
            width = width * 10 + (*p - '0');
            p++;
        }
        if (*p == '.') {
            p++;
            prec = 0;
            while (*p >= '0' && *p <= '9') {
                prec = prec * 10 + (*p - '0');
                p++;
            }
        }
        // 长度修饰：本平台只有 32 位，l / h 一律忽略
        while (*p == 'l' || *p == 'h' || *p == 'z')
            p++;

        switch (*p) {
        case 'c':
            uart_putc((char)va_arg(ap, int));
            total++;
            break;
        case 's': {
            const char *s = va_arg(ap, const char *);
            if (!s) s = "(null)";
            while (*s) { uart_putc(*s++); total++; }
            break;
        }
        case 'd': {
            int32_t v = va_arg(ap, int32_t);
            if (v < 0) {
                uart_putc('-');
                total++;
                total += out_padded((uint32_t)(-(int64_t)v), 10, 0,
                                    width - 1, '0', zero_pad);
            } else {
                total += out_padded((uint32_t)v, 10, 0, width, '0', zero_pad);
            }
            break;
        }
        case 'u':
            total += out_padded(va_arg(ap, uint32_t), 10, 0, width, '0', zero_pad);
            break;
        case 'x':
            total += out_padded(va_arg(ap, uint32_t), 16, 0, width, '0', zero_pad);
            break;
        case 'X':
            total += out_padded(va_arg(ap, uint32_t), 16, 1, width, '0', zero_pad);
            break;
        case 'p':
            uart_putc('0');
            uart_putc('x');
            total += 2;
            total += out_padded((uint32_t)va_arg(ap, void *), 16, 0, 8, '0', 1);
            break;
        case 'f':
            total += out_float(va_arg(ap, double), (prec < 0) ? 6 : prec);
            break;
        case '%':
            uart_putc('%');
            total++;
            break;
        default:
            uart_putc('%');
            uart_putc(*p);
            total += 2;
            break;
        }
    }

    va_end(ap);
    return total;
}
