# 技术总结：RV32IM SoC on XC7Z020

## 1. 系统与微架构

本项目在 Xilinx XC7Z020（MicroZus-20）的纯 PL 侧实现了一套完整的 RV32IM SoC，不依赖 PS 侧软件即可独立运行，同时提供 PS↔PL 控制面 Mailbox 与 DDR 访问通路。

| 层次 | 模块 | 关键实现 |
|---|---|---|
| CPU | `rtl/core` | RV32IM 五级流水，支持 CSR/ZICSR、CLINT 中断与 machine external trap hook；为规避 GCC 13+ 变化，工具链编译参数固定 `-march=rv32im_zicsr` |
| 总线 | `rtl/bus` | AXI4-Lite 互连、地址译码、调试口；访存约 6～7 周期/次，是主要性能瓶颈 |
| 外设 | `rtl/periph` | UART、CLINT、GPIO |
| SoC | `rtl/soc` | 顶层 SoC、BRAM、板级顶层；寄存器窗口 `0xF000_0060..7F` 为 DMA，`0xF000_0080..FF` 为 CNN 加速器 |
| 调试 | `rtl/dbg` | BSCANE2/USER1 JTAG 逻辑串口，无硬件串口即可回读 printf（长文本约 1/3 字符误码，结构化输出可用） |

综合与时序（A2 基线）：50 MHz 下 LUT 3,252（6.1%）、FF 2,864（2.7%）、RAMB36E1 16、DSP48E1 12，WNS +3.0～+4.3 ns；频率扫描表明逻辑上限约 70～75 MHz。

## 2. 阶段演进与量化结果

### 2.1 基础验证与规范修复（2026-12-06 ～ 12-09）
- A0/A1/A2：PS/DDR 校准、DDR delay sweep、PL→HP0→DDR 通路打通。
- CoreMark 基线（A2）：1.247 CoreMark/MHz，62.36 iter/s @ 50 MHz（700 iter），IPC 0.359（CPI 2.78）；三路算法 CRC 0xe714/0x1fd7/0x8e3a 与 x86 GCC 参考逐位一致，仿真与硅片逐周期吻合。
- 规范缺口修复：FENCE 立即数与 `mstatus` 写掩码，附 `test_fixes` 回归。
- 最小抢占式内核：轮转调度与上下文切换板卡实测；定位 `-O2` 下缺失 `volatile` 导致的任务死锁。

### 2.2 访存与系统软件（A3 / P3-1 / P4 / B1–B3）
- A3 DDR 数据区：无 cache 时 31.31 iter/s（相对 A2 代价 1.99×）；加入 2 KB D-cache 后 **70.10 iter/s**，反超 A2 基线 **1.12×**，命中率 99.999%。
- P3-1：cache flush/invalidate 寄存器板级 PASS。
- P4 GP0 mailbox：协议 v1 语义硬件全部兑现；B1 READY 广播板级 PASS。
- 间歇性节流根因：A9 时钟二值化门控，触发与长寿命 `hw_server` 实例强相关；缓解措施为关键跑前重启 `hw_server`。
- B2 生产 FSBL READY 广播：3/3 跑 × UART / GP0-force-probe / OCM 三重证据，settle 墙钟 Δ = 8.948～9.018 s。
- B3 CoreMark + mailbox 共存单一镜像：3/3 跑 PASS_ALL_RUNS，settle Δ = 8.974～9.967 s，ITPS 70.0996 与 cache 基线一致，门控阶段零可测开销。形态为单一 bit（P4 mailbox RTL + 合并固件：魔数门控 → 等 READY 广播 → ACK → CoreMark 800 iter 端到端），PS 侧使用生产 FSBL v12。

### 2.3 DMA 引擎（P5，2026-12-13）
- RTL：`rv_ddr_arb` + `rv_dma`（`0xF000_0060..7F`）+ `rv_bram_port_mux`；单元 TB `tb_dma` T1–T7 PASS。
- 板级：PASS_ALL_RUNS（2/2）；T1 DDR→BRAM 16.7 MB/s、T2 BRAM→DDR 33.3 MB/s、T3 DDR→DDR 16.6 MB/s，CPU memcpy 基线 2.82 MB/s，加速比约 5.9×；ERRCHK `err_code=1` 硬件生效。
- 零回归：新 RTL 重建 maint800 配置板级复现 70.098778 iter/s / 1.1241× / status=0x2 / 三路 CRC 全命中。

### 2.4 硬件 CNN 与双模型推理（P6 / P8，2026-12-13）
- `rv_cnn`：硬布线 int8 MNIST 网络 `conv1(1→8,3×3)→relu→pool→conv2(8→16,3×3)→relu→pool→FC(784→10)`，寄存器窗口 `0xF000_0080..00FF`；单元 TB `tb_cnn` T1–T6 PASS。
- P6 板级：PASS_ALL_RUNS（2/2），10/10 argmax 正确；332,446 cycles/图（≈6.6 ms @ 50 MHz，十图完全相等）；相对软件基线 4,706,769 cycles/image 引擎加速 14.15×、端到端（含灌入与 UART 打印）6.10×；HW logits 与板级软件黄金 100/100 逐位一致。
- P8 Fashion-MNIST：复用 `rv_cnn` 数据通路，以 `FASHION_MODEL` 宏切换 conv2 重量化移位 `SH_C2=9→7`、`RND_C2=256→64`（根因：MNIST 调校值在 fashion 核尺寸下多移 2 位导致 logits 失真）。板级 PASS_ALL_RUNS（2/2），自测 10/10 ×2 跑、t10k 抽样 14/20 两轮逐图一致；全量 10k int8 复核 acc = 0.8126，Coat 0.35 / Shirt 0.428 为上装混淆弱类。

### 2.5 中断聚合器（P9，2026-12-14）
- `rv_irq_agg` / PLIC-lite：8 源 pending/enable 聚合、machine external trap hook 分发、`irq_demo` T1–T5；板级固件启用 FSBL 魔数门控，避免 DDR 校准前 DMA 访问。
- 单元 TB T1–T7 PASS（286 cycles），全量仿真回归 9/9 PASS；板级冷启动 PASS_ALL_RUNS（2/2）：T1 UART echo、T2 DMA IRQ + 轮询对比、T3 DMA 错误 IRQ、T4 cache 维护 IRQ 全过；T5 两轮按键未按，诚实记 SKIP nokey。

## 3. 工程组织与复现纪律

- 仿真入口：`scripts/regress.sh`（全量 9 项）、`scripts/run_coremark.sh`、`scripts/coremark_ipc.sh`、`sim/Makefile`（含 `make cnn_fashion`）。
- FPGA 入口：`fpga/scripts/vivado_smoke.sh`、`vivado_impl.sh`、`vivado_fmax.sh`；板级自动化在 `verify/*/` 与各 `*_board_accept.ps1`、`scripts/p9_board_accept.ps1`。
- 板级纪律：JTAG 线给板供电，禁止拔线实验；反复 `fpga -f` 前先 `rst -system`；DDR/DMA 访问须先满足 FSBL 门控并遵守 cache 维护协议；关键跑前重启 `hw_server`。
- 文档权威顺序：阶段验收证据 > 阶段计划执行记录 > 早期 `docs/PLAN.md` 中的历史规划；`docs/A3_REPORT.md` 为 A3/cache/P3-1 的唯一技术报告。
