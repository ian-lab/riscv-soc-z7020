# 验证矩阵与证据索引

本索引汇总仿真与板级验收入口、原始证据目录和关键结论。阶段状态以 `verify/` 下原始证据与各阶段计划的执行记录为准。

## 1. 仿真回归

| 命令 | 范围 | 预期结论 |
|---|---|---|
| `bash scripts/run_sim.sh core` | 核心定向自检 | `RESULT: PASS` |
| `bash scripts/regress.sh` | 全量 9 项：core / soc×5 / mailbox / ddr-path / irqagg | 9/9 PASS |
| `bash scripts/run_coremark.sh 1` | CoreMark 跑分 + 三路 CRC 校验 | 0xe714 / 0x1fd7 / 0x8e3a 与 x86 GCC 一致 |
| `bash scripts/coremark_ipc.sh 1` | CoreMark + IPC / 访存停顿剖析 | IPC 0.359、访存停顿占比 64% |
| `make -C sim cnn_fashion` | Fashion-MNIST golden TB（10 图） | BIT-EXACT |

单元 TB 另含 `tb_dma` T1–T7、`tb_cnn` T1–T6、`tb_cnn` golden_fashion 与 P9 `rv_irq_agg` T1–T7（286 cycles）。

## 2. 板级验收证据

| 阶段 | 证据目录 | 结论摘要 |
|---|---|---|
| A3 / P3-1 | `docs/A3_REPORT.md` | 2 KB D-cache 后 70.10 iter/s（1.12× A2），命中率 99.999%；flush/invalidate PASS |
| P4 / B1–B3 | `docs/gp0_mailbox_protocol.md`、`verify/b2_ready_prod/`、`verify/b3_coexist/` | B2 PASS（3/3 跑×UART / GP0-force-probe / OCM）；B3 PASS_ALL_RUNS（3/3 跑，ITPS 70.0996，Δ=8.974～9.967 s） |
| 节流调查 | `verify/diag_b1_throttle/b1_throttle_investigation_ledger.md` | 机制 = A9 时钟二值化门控；触发与长寿命 `hw_server` 相关；跑前重启缓解 |
| P5 DMA | `verify/p5_dma/`、`docs/P5_DMA_PLAN.md` | PASS_ALL_RUNS（2/2）；16.7 / 33.3 / 16.6 MB/s，约 5.9× CPU memcpy；ERRCHK 生效 |
| P6 CNN | `verify/p6_cnn/`、`docs/P6_CNN_PLAN.md` | PASS_ALL_RUNS（2/2）；10/10 argmax、332,446 cycles/图、14.15× 引擎加速、HW/SW logits 100/100 一致 |
| P8 Fashion | `verify/p8_fashion/`、`docs/P8_FASHION_PLAN.md` | PASS_ALL_RUNS（2/2）；自测 10/10 ×2、t10k 抽样 14/20 逐图一致；全量 10k acc=0.8126 |
| P9 IRQ | `verify/p9_irq/evidence/20261214_225127/`、`docs/P9_IRQ_PLAN.md` §8.8 | PASS_ALL_RUNS（2/2）；T1–T4 PASS，T5 SKIP nokey（按键未按，不得宣称 GPIO 已实体触发） |
| 历史清理 | `verify/cleanup_20261214/` | 2026-12-14 删除依据、验证范围与保留边界记录 |

## 3. 板级工具与固件镜像

- `tools/win/`：Windows 侧一键烧写、CoreMark 跑分、最小内核运行、串口捕获与读取脚本；入口说明见 `tools/win/README.md`。
- `fpga/scripts/`、`fpga/tcl/`：Vivado 综合/实现/频率扫描、XSCT 烧写、JTAG 控制台及诊断脚本。
- `docs/jtag_flashing.md`：JTAG 链路排障结论与固化流程（`<VIVADO_ROOT>\bin\xsdb.bat` + `hw_server:3121`、串口捕获先行）。
- `out/*.hex`：9 个预编译固件镜像（hello、test_basic/periph/axierr、irq_demo / irq_demo_brd、cnn_infer / cnn_hw_demo / cnn_uart_recog），可由 `scripts/build_sw.sh` 与对应应用重建。

## 4. 判据与纪律

1. 性能与正确性结论必须附板级原始日志或三重证据（UART / GP0-force-probe / OCM），不以单次 console 文本下结论。
2. DDR 与 DMA 访问先满足 FSBL 门控；写回 cache 数据参与 DMA 时遵守 flush/invalidate 维护协议。
3. 关键跑前重启 `hw_server`；JTAG 线供电，禁止拔线实验；反复 `fpga -f` 前先 `rst -system`。
4. 未触发的测试项如实记 SKIP，不纳入 PASS 统计。
