//============================================================================
// soc.h - SoC 寄存器映射与内联访问
//============================================================================
#ifndef SOC_H
#define SOC_H

#include <stdint.h>

// ------------------------- 地址映射 -------------------------
#define UART_BASE    0x10000000u
#define GPIO_BASE    0x10001000u
#define CLINT_BASE   0x10002000u
#define SIM_BASE     0xF0000000u

// ------------------------- UART -------------------------
#define UART_TX      (*(volatile uint32_t *)(UART_BASE + 0x00))
#define UART_RX      (*(volatile uint32_t *)(UART_BASE + 0x00))
#define UART_STAT    (*(volatile uint32_t *)(UART_BASE + 0x04))
#define UART_CTRL    (*(volatile uint32_t *)(UART_BASE + 0x08))
#define UART_DIV     (*(volatile uint32_t *)(UART_BASE + 0x0C))

#define UART_ST_RX_AVAIL   (1u << 0)
#define UART_ST_TX_BUSY    (1u << 1)

// ------------------------- GPIO -------------------------
#define GPIO_LED     (*(volatile uint32_t *)(GPIO_BASE + 0x00))
#define GPIO_KEY     (*(volatile uint32_t *)(GPIO_BASE + 0x04))

// ------------------------- CLINT -------------------------
#define CLINT_MTIME_LO      (*(volatile uint32_t *)(CLINT_BASE + 0x00))
#define CLINT_MTIME_HI      (*(volatile uint32_t *)(CLINT_BASE + 0x04))
#define CLINT_MTIMECMP_LO   (*(volatile uint32_t *)(CLINT_BASE + 0x08))
#define CLINT_MTIMECMP_HI   (*(volatile uint32_t *)(CLINT_BASE + 0x0C))

// ------------------------- 仿真退出口 -------------------------
#define SIM_EXIT_CODE   (*(volatile uint32_t *)(SIM_BASE + 0x00))
#define SIM_FAIL_ID     (*(volatile uint32_t *)(SIM_BASE + 0x04))

// ------------------------- JTAG 调试字节口 -------------------------
// 写低 8 位：经 BSCANE2(USER1) 送出，host 用 xsdb 的 jtag sequence 取走。
// 无串口时靠它拿 printf 输出，不阻塞 CPU（FIFO 满则丢字节）。
#define DBG_TX          (*(volatile uint32_t *)(SIM_BASE + 0x10))

// ------------------------- D-cache 维护 -------------------------
// 命令寄存器：bit0=flush 脏行，bit1=invalidate 有效行。
// invalidate-only 会丢弃 dirty 数据；先让 PS/DMA 停止访问，再按数据方向
// 使用 flush、invalidate 或 flush+invalidate。写事务应答会等待整个操作完成。
#define SOC_DCACHE_MAINT_CMD    (*(volatile uint32_t *)(SIM_BASE + 0x54))
#define SOC_DCACHE_MAINT_STATUS (*(volatile uint32_t *)(SIM_BASE + 0x58))
#define SOC_DCACHE_MAINT_FLUSH      (1u << 0)
#define SOC_DCACHE_MAINT_INVALIDATE (1u << 1)
#define SOC_DCACHE_MAINT_BUSY       (1u << 0)
#define SOC_DCACHE_MAINT_DONE       (1u << 1)

static inline uint32_t soc_dcache_maint_status(void) {
    __asm__ volatile ("fence rw, rw" ::: "memory");
    return SOC_DCACHE_MAINT_STATUS;
}

static inline void soc_dcache_maint(uint32_t command) {
    __asm__ volatile ("fence rw, rw" ::: "memory");
    SOC_DCACHE_MAINT_CMD = command & 3u;
    __asm__ volatile ("fence rw, rw" ::: "memory");
    while (soc_dcache_maint_status() & SOC_DCACHE_MAINT_BUSY) { }
    __asm__ volatile ("fence rw, rw" ::: "memory");
}

static inline void soc_dcache_flush(void) {
    soc_dcache_maint(SOC_DCACHE_MAINT_FLUSH);
}

static inline void soc_dcache_invalidate(void) {
    soc_dcache_maint(SOC_DCACHE_MAINT_INVALIDATE);
}

static inline void soc_dcache_flush_invalidate(void) {
    soc_dcache_maint(SOC_DCACHE_MAINT_FLUSH | SOC_DCACHE_MAINT_INVALIDATE);
}

// ------------------------- P6 CNN accelerator (rv_cnn) -------------------------
// Register window 0xF000_0080..0x00FF (misc page idle area, SoC intercepts decode at d_* layer,
// following the cache-maint/DMA precedent). CTRL bits must be written individually, do not combine.
// See rtl/accel/rv_cnn.v header comment and docs/P6_CNN_PLAN.md section 3.2 for details.
#define SOC_CNN_CTRL     (*(volatile uint32_t *)(SIM_BASE + 0x80)) // W: [0]GO [1]CLR_IN [2]CLR_WT
#define SOC_CNN_STATUS   (*(volatile uint32_t *)(SIM_BASE + 0x84)) // R: [0]busy [1]done sticky [2]err [7:4]err_code
#define SOC_CNN_CYCLES   (*(volatile uint32_t *)(SIM_BASE + 0x88)) // R: engine active cycles (frozen after done)
#define SOC_CNN_IN_CNT   (*(volatile uint32_t *)(SIM_BASE + 0x8C)) // R: input bytes loaded (0..784)
#define SOC_CNN_IN_DATA  (*(volatile uint32_t *)(SIM_BASE + 0x90)) // W: append 4 pixels per word (LSB first)
#define SOC_CNN_WT_CNT   (*(volatile uint32_t *)(SIM_BASE + 0x94)) // R: weight blob bytes loaded (0..9200)
#define SOC_CNN_WT_DATA  (*(volatile uint32_t *)(SIM_BASE + 0x98)) // W: append 4 bytes per word (LSB first)
#define SOC_CNN_LOGIT(i) (*(volatile uint32_t *)(SIM_BASE + 0xA4 + 4u * (i))) // R: logits[0..9], valid after done

#define SOC_CNN_GO       (1u << 0)
#define SOC_CNN_CLR_IN   (1u << 1)
#define SOC_CNN_CLR_WT   (1u << 2)
#define SOC_CNN_ST_BUSY  (1u << 0)
#define SOC_CNN_ST_DONE  (1u << 1)
#define SOC_CNN_ST_ERR   (1u << 2)
// ------------------------- CSR 辅助 -------------------------
static inline void irq_enable(void)  { __asm__ volatile ("csrsi mstatus, 8"); }
static inline void irq_disable(void) { __asm__ volatile ("csrci mstatus, 8"); }

static inline void mie_write(uint32_t v) {
    __asm__ volatile ("csrw mie, %0" :: "r"(v));
}

static inline uint32_t mcause_read(void) {
    uint32_t v;
    __asm__ volatile ("csrr %0, mcause" : "=r"(v));
    return v;
}

// ------------------------- 外设操作 -------------------------
void     uart_putc(char c);
char     uart_getc(void);
void     uart_puts(const char *s);

void     clint_set_cmp(uint64_t v);       // 设定绝对比较值
uint64_t clint_mtime(void);
void     timer_set_hook(void (*fn)(void));  // 注册定时器中断回调（陷阱层已负责解除比较）

// 退出：code==0 视为通过
void     soc_exit(int code);

// C 层陷阱入口（由 crt0 调用），返回新的 mepc
uint32_t trap_handler_c(uint32_t cause, uint32_t epc);

// printf（返回输出字符数，便于 CoreMark 之类需要计数的地方使用）
int      printf(const char *fmt, ...);

// 供编译器生成的隐式调用
void    *memcpy(void *d, const void *s, unsigned n);
void    *memset(void *d, int c, unsigned n);
void    *memmove(void *d, const void *s, unsigned n);
unsigned strlen(const char *s);

// ------------------------- GP0 mailbox (PS<->PL control plane) -------------------------
// Core-side window 0xF010_0000 (demux index 6). Register semantics and access
// rules per rtl/bus/rv_gp0_mailbox.v header: each register has exactly one
// writing side; cross-side writes and out-of-range offsets return SLVERR (2'b11)
// per RTL L84/L85 (header comments aligned 2026-12-13; historical text said DECERR).
// PS-side view uses base 0x4000_0000 via M_AXI_GP0 (FSBL side, C2 scope).
#define MB_BASE            0xF0100000u
#define MB_O_PS_SEQ_W      0x00u           // PS message seq:  GP0 write / core read
#define MB_O_PS_CMD        0x04u           // PS command code: GP0 write / core read
#define MB_O_PS_PAYLOAD    0x08u           // PS parameter:    GP0 write / core read
#define MB_O_PL_STATUS     0x0Cu           // PL status bit0=busy: core write / GP0 read
#define MB_O_PL_SEQ_R      0x10u           // PL response seq: core write / GP0 read
#define MB_O_PL_PAYLOAD    0x14u           // PL response val: core write / GP0 read
#define MB_O_MB_ID         0x18u           // path identity constant (read)
#define MB_O_HEARTBEAT     0x1Cu           // free-run heartbeat @ clk (read)
#define MB_ID_VALUE        0x4D423100u     // "MB1": readback proves the path is real

static inline uint32_t mb_read(uint32_t off) {
    return *(volatile uint32_t *)((unsigned long)MB_BASE + off);
}

static inline void mb_write(uint32_t off, uint32_t v) {
    *(volatile uint32_t *)((unsigned long)MB_BASE + off) = v;
}

// ------------------------- P9 中断聚合器（rv_irq_agg，PLIC-lite） -------------------------
// 页 0xF020_0000（demux index 7）：多源脉冲锁存 -> 单电平线接核 irq_ext。
// 语义与源分配见 rtl/periph/rv_irq_agg.v 头注释与 docs/P9_IRQ_PLAN.md §4。
#define IRQ_AGG_BASE    0xF0200000u
#define IRQ_AGG_PENDING (*(volatile uint32_t *)(IRQ_AGG_BASE + 0x00)) // R/W1C 事件粘滞位（脉冲置位，写 1 按字节选通清除）
#define IRQ_AGG_ENABLE  (*(volatile uint32_t *)(IRQ_AGG_BASE + 0x04)) // RW 源使能掩码（软件纪律：恒整字写）
#define IRQ_AGG_ID      (*(volatile uint32_t *)(IRQ_AGG_BASE + 0x08)) // R: 0x49414731（"IAG1"，读回即证明通路真实）

#define IRQ_SRC_UART_RX     0   // rv_uart.irq（rx_valid && ctrl[0]，设备级+控制器级双重使能）
#define IRQ_SRC_DMA         1   // rv_dma.irq_pulse（done | err，成败读 STATUS 区分）
#define IRQ_SRC_MAILBOX     2   // rv_gp0_mailbox.evt_pulse（GP0 侧写 PS_SEQ_W 属主拍）
#define IRQ_SRC_CACHE_MAINT 3   // cache FSM dc_maint_status done 上升沿
#define IRQ_SRC_GPIO_EDGE   4   // rv_gpio.irq_edge（key 任意变化，两级同步）
#define IRQ_BIT(b)          (1u << (b))

void irq_hook_set(int bit, void (*fn)(void)); // 注册外部中断回调（trap.c 按位序分发，处理后 W1C）
#endif // SOC_H
