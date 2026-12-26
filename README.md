# RISC-V SoC on MicroZus-20 (XC7Z020)

从零实现的 **RV32IM 五级流水 SoC**，纯 PL 独立运行，已在真实 FPGA 板卡上完成多阶段验证。仓库包含完整 RTL、testbench、裸机软件、FPGA 构建与烧写脚本、阶段方案/报告以及板级验收证据。

## 已验证基线（A2，2026-12-06）

| 维度 | 结果 |
|---|---|
| 板卡 | MicroZus-20 / XC7Z020 + CLG400 |
| 资源 | LUT 3,252（6.1%）、FF 2,864（2.7%）、RAMB36E1 16、DSP48E1 12 |
| 时序 | 50 MHz 下 WNS +3.0 ~ +4.3 ns；实测逻辑上限约 70～75 MHz |
| CoreMark | 板上 **1.247 CoreMark/MHz**（62.36 iter/s @ 50 MHz，700 次迭代） |
| 正确性 | 三路算法 CRC（0xe714 / 0x1fd7 / 0x8e3a）与 x86 GCC 参考逐位一致；仿真与硅片逐周期吻合 |
| IPC | 0.359（CPI 2.78），64% 周期耗在访存停顿 |
| 调试 | 自研 BSCANE2/USER1 JTAG 逻辑串口，可无硬件串口回读 printf |

板卡要点：PL 时钟 K17 = 50 MHz，PL 复位 E17；LED M15/G14/M17/G15 为**低电平点亮**（与手册相反）；按键 M19/M20/L16/F16。板载 USB-UART 接在 PS MIO48/49，纯 PL 不可直接使用，UART 经 JM1 排针引出（详见 `docs/PLAN.md` 风险 R1 与 `docs/jm1_uart_wiring.md`）。

## 阶段成果（截至 2026-12-14）

| 阶段 | 能力 | 板级结论 |
|---|---|---|
| A3 / P3-1 | DDR 数据区 + 2 KB D-cache、cache flush/invalidate | 70.10 iter/s，较 A2 基线 1.12×（命中率 99.999%）；维护寄存器 PASS |
| P4 / B1–B3 | GP0 mailbox 协议 v1、生产 FSBL READY 广播、CoreMark 与 mailbox 共存单一镜像 | B2 PASS（3/3 跑×三重证据）；B3 PASS_ALL_RUNS（3/3 跑，ITPS 70.0996，门控阶段零可测开销） |
| P5 | DMA 引擎 v1（`rv_ddr_arb` + `rv_dma` + `rv_bram_port_mux`） | PASS_ALL_RUNS（2/2）；DDR→BRAM 16.7、BRAM→DDR 33.3、DDR→DDR 16.6 MB/s，约 5.9× CPU memcpy；新 RTL 零回归 |
| P6 | 硬件 CNN 加速器 `rv_cnn`（int8 MNIST，硬布线 conv→relu→pool→FC） | PASS_ALL_RUNS（2/2）；10/10 argmax 正确，332,446 cycles/图（≈6.6 ms @ 50 MHz），引擎加速 14.15×、端到端 6.10×；HW/SW logits 100/100 逐位一致 |
| P8 | Fashion-MNIST 双模型硬件推理（复用 `rv_cnn`，`FASHION_MODEL` 切换量化参数） | PASS_ALL_RUNS（2/2）；全量 10k int8 复核 acc = 0.8126 |
| P9 | 中断聚合器 `rv_irq_agg` / PLIC-lite（8 源 pending/enable，machine external trap hook） | 单元 TB T1–T7 PASS，全量回归 9/9 PASS，板级 PASS_ALL_RUNS（2/2：T1–T4 通过，T5 因按键未按记 SKIP nokey） |

另完成 A0 PS/DDR 校准、A1 DDR delay sweep、A2 PL→HP0→DDR 通路、最小抢占式内核、FENCE/mstatus 规范缺口修复与间歇性节流根因调查（A9 时钟二值化门控 + 长寿命 `hw_server` 触发；跑前重启缓解）。完整技术脉络见 [`docs/SUMMARY.md`](docs/SUMMARY.md)，证据路径与复现命令见 [`docs/VERIFICATION_INDEX.md`](docs/VERIFICATION_INDEX.md)。

## 目录结构

```
.
├── rtl/          # core(五级流水) / bus(AXI4-Lite) / periph(UART,CLINT,GPIO) / soc / dbg(JTAG 逻辑串口)
├── tb/           # 单元与 SoC 级 testbench、CNN golden 向量
├── sw/           # 裸机启动、C 运行时、应用示例与 CoreMark 官方源码(Apache-2.0)+移植层
├── fpga/         # 约束、Vivado 批处理、XSCT 烧写、JTAG 控制台与 ps7_init 配置
├── sim/          # Makefile 与分层仿真入口（运行产物不入库）
├── scripts/      # 回归、构建、固件转换与板级编排脚本
├── tools/win/    # Windows 侧一键烧写/跑分/串口捕获脚本
├── docs/         # 计划、技术报告、协议规范、排障记录与文档索引
├── verify/       # 各阶段板级验收证据、日志与失败复盘台账
└── out/          # 可直接烧写/仿真的预编译 .hex 固件镜像
```

## 快速开始

```bash
# 仿真
bash scripts/run_sim.sh core          # 核心定向自检（应输出 RESULT: PASS）
bash scripts/regress.sh               # 全量回归 9 项（core / soc×5 / mailbox / ddr-path / irqagg）
bash scripts/run_coremark.sh 1        # CoreMark 跑分 + CRC 校验
bash scripts/coremark_ipc.sh 1        # CoreMark + IPC / 访存剖析

# FPGA 综合与实现
bash fpga/scripts/vivado_smoke.sh     # Vivado 器件支持冒烟
bash fpga/scripts/vivado_impl.sh hello          # 综合 + 实现 + 比特流
bash fpga/scripts/vivado_fmax.sh 13              # 频率扫描（13 ns ≈ 76.9 MHz）
```

板级烧写与验收：现行流程采用 Windows 原生 `<VIVADO_ROOT>\bin\xsdb.bat` + `hw_server`（端口 3121），脚本位于 `tools/win/`，详见 `tools/win/README.md` 与 `docs/jtag_flashing.md`。关键跑前重启 `hw_server`；串口捕获先于烧写；JTAG 线为板卡供电，勿做拔线实验。

工具链：`<$HOME>/toolchains/xpack-riscv-none-elf-gcc-15.2.0-1/bin`，编译必须使用 `-march=rv32im_zicsr`（GCC 13+ 起 CSR 指令不再隐含于 `rv32i`）；Vivado/SDK 2018.3。

## 文档导航

- [`docs/README.md`](docs/README.md)：文档索引与维护约定
- [`docs/SUMMARY.md`](docs/SUMMARY.md)：架构、阶段演进与量化结果总结
- [`docs/VERIFICATION_INDEX.md`](docs/VERIFICATION_INDEX.md)：验证矩阵与证据索引
- [`docs/CODEMAP.md`](docs/CODEMAP.md)：源码、固件、TB 与脚本维护边界
- [`docs/A3_REPORT.md`](docs/A3_REPORT.md)：DDR/CoreMark/2 KB cache 实测与技术分析
- [`docs/gp0_mailbox_protocol.md`](docs/gp0_mailbox_protocol.md)：PS↔PL 控制面协议与证据链
- [`docs/P5_DMA_PLAN.md`](docs/P5_DMA_PLAN.md)、[`docs/P6_CNN_PLAN.md`](docs/P6_CNN_PLAN.md)、[`docs/P8_FASHION_PLAN.md`](docs/P8_FASHION_PLAN.md)、[`docs/P9_IRQ_PLAN.md`](docs/P9_IRQ_PLAN.md)：各阶段方案与执行记录
- [`docs/jtag_flashing.md`](docs/jtag_flashing.md)、[`tools/win/README.md`](tools/win/README.md)：烧写链路排障与工具集

## 已知限制

- JTAG 逻辑串口长文本约有 1/3 字符误码，适合读 PASS/FAIL、周期数、分数等结构化结果，不适合逐字校对；根治需硬件串口或异步 FIFO + 格雷码指针。
- 访存是主要性能瓶颈（数据访问走 AXI4-Lite，约 6～7 周期/次）；2 KB D-cache 已将 A3 反超 A2 基线 1.12×。
- P9 T5 两轮按键未按，仅记 SKIP nokey，不能宣称 GPIO 中断已实体触发；节流调查中 `hw_server` 内部机制与电气层复现仍为开放项。
