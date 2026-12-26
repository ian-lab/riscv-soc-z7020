# JM1 外接 USB-TTL 接线指南

板载 CP2102 接在 **PS 的 MIO48/49**，纯 PL 设计用不了。因此把 UART 引到 **JM1 排针**，
外接一个 3.3V USB-TTL 模块。

## 需要的材料

- USB-TTL 模块一个（CH340 / CP2102 / FT232 均可，**必须支持 3.3V 电平**）
- 杜邦线 3 根（母对母或母对公，视模块引脚而定）

## 接线表（只有 3 根，VCC 不接）

| USB-TTL 模块 | JM1 排针 | FPGA 引脚 | SoC 信号 | 说明 |
|---|---|---|---|---|
| **RXD** | **Pin 9** | R19 | `uart_tx` | 交叉：板子发 → 模块收 |
| **TXD** | **Pin 10** | T19 | `uart_rx` | 交叉：模块发 → 板子收 |
| **GND** | **Pin 12** | — | — | 必须共地 |
| VCC | 不接 | — | — | 板子独立供电，**绝不接 Pin 11（5V）** |

**三个最常见的错误：**
1. TX/RX 直连（应交叉）—— 现象是串口完全无输出。
2. 接了 VCC 或误接 Pin 11（5V）—— 可能损坏 FPGA IO。
3. 模块跳线设在 5V —— JM1 Bank34 默认 3.3V，必须设 3.3V。

## 如何在排针上定位 Pin 9 / 10 / 12

JM1 是 **2×20 排针，2.54 mm 间距**。编号按「行」排列：

```
        奇数列      偶数列
第1行      1          2
第2行      3          4
第3行      5          6
第4行      7          8
第5行      9  ←→     10     ← TX/RX 在这一行
第6行     11 (5V)    12 (GND) ← GND 在这一行
  ...     29 (3.3V)  30 (GND)
```

**定位方法 A（看丝印）：** 找板子上 `JM1` 丝印旁的 `1` 或白色方框/三角标记，
那是 Pin 1。从 Pin 1 往下数 5 行即 Pin 9/10，再下一行是 Pin 11/12。

**定位方法 B（万用表，更可靠）：** 板子**断电**，万用表蜂鸣档：
- 一头接板上已知 GND（如 DC 座外壳、J19 的 GND），另一头在 JM1 上找，
  会找到两个蜂鸣的针脚：**Pin 12 和 Pin 30**。
- Pin 12 靠近排针一端，Pin 30 在中间偏下。
- 找到 Pin 12 后，它**正上方**就是 Pin 10（TXD 接待），Pin 10 **左边**就是 Pin 9（RXD 接待）。

## 电脑端设置

- 波特率 **115200**，8 数据位，无校验，1 停止位（8N1），无流控
- Windows 设备管理器确认 COM 号；Linux 通常是 `/dev/ttyUSB0`

```bash
# Linux 快速查看
minicom -D /dev/ttyUSB0 -b 115200
# 或
screen /dev/ttyUSB0 115200
```

## 板端配合

UART 信号在 XDC 中已约束好（`fpga/constrs/microzus_20.xdc`）：

```
set_property -dict {PACKAGE_PIN R19 IOSTANDARD LVCMOS33} [get_ports uart_tx]
set_property -dict {PACKAGE_PIN T19 IOSTANDARD LVCMOS33 PULLUP true} [get_ports uart_rx]
```

`printf` / `uart_putc` 会**同时**写硬件 UART 和 JTAG 调试缓冲，两套输出并行，互不干扰。

烧写带打印的程序：

```bash
bash fpga/scripts/xsct_program.sh out/hello.bit
```

注意：烧写仍需 JTAG 线插在 **J19**；USB-TTL 插在 **JM1**，两者可以同时接，不冲突。

## 相关文档

- `docs/jtag_flashing.md`：JTAG 烧写链路排障与固化流程
- `docs/PLAN.md`：工程主文档（风险 R1 的解决记录）
- `tools/win/README.md`：Windows 侧烧写/串口工具集
