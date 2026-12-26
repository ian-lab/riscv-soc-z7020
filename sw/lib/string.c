//============================================================================
// string.c - 编译器可能隐式调用的基础内存函数
//============================================================================
#include "soc.h"

void *memcpy(void *d, const void *s, unsigned n)
{
    unsigned char *dp = (unsigned char *)d;
    const unsigned char *sp = (const unsigned char *)s;
    while (n--)
        *dp++ = *sp++;
    return d;
}

void *memset(void *d, int c, unsigned n)
{
    unsigned char *dp = (unsigned char *)d;
    while (n--)
        *dp++ = (unsigned char)c;
    return d;
}

void *memmove(void *d, const void *s, unsigned n)
{
    unsigned char *dp = (unsigned char *)d;
    const unsigned char *sp = (const unsigned char *)s;
    if (dp < sp) {
        while (n--)
            *dp++ = *sp++;
    } else {
        dp += n;
        sp += n;
        while (n--)
            *--dp = *--sp;
    }
    return d;
}

unsigned strlen(const char *s)
{
    unsigned n = 0;
    while (*s++)
        n++;
    return n;
}
