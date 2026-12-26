//============================================================================
// uart.c - UART 轮询驱动
//============================================================================
#include "soc.h"

void uart_putc(char c)
{
    while (UART_STAT & UART_ST_TX_BUSY)
        ;
    UART_TX = (uint32_t)(uint8_t)c;
#ifndef UART_NO_DBG_MIRROR
    // 默认同送 JTAG；A3 诊断构建可定义 UART_NO_DBG_MIRROR 隔离 DBG_TX。
    DBG_TX  = (uint32_t)(uint8_t)c;
#endif
}

char uart_getc(void)
{
    while (!(UART_STAT & UART_ST_RX_AVAIL))
        ;
    return (char)(UART_RX & 0xFFu);
}

void uart_puts(const char *s)
{
    while (*s)
        uart_putc(*s++);
}
