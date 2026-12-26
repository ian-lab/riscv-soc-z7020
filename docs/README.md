# 文档索引与维护约定

更新：2026-12-14。仓库源码与阶段验收证据是技术事实来源；Windows 工作区保存板级产物和文档镜像。
历史计划不因整理而删除；其中的旧状态不能覆盖后续验收记录。

## 当前入口

- [项目总览](../README.md)：环境、已验证能力、复现入口。
- [技术总结](SUMMARY.md)：微架构、阶段演进与量化结果。
- [验证矩阵与证据索引](VERIFICATION_INDEX.md)：仿真回归、板级证据与判据纪律。
- [代码地图](CODEMAP.md)：RTL / 固件 / TB / 工具脚本的分工和维护规则。
- [A3 唯一技术报告](A3_REPORT.md)：DDR/CoreMark、2KB cache、P3-1 维护的实测结论。
- [整理记录](CLEANUP_20261214.md)：本次删除依据、验证范围和保留边界。

## 阶段与验收

| 阶段 | 入口 | 状态与范围 |
|---|---|---|
| 内核 | [mini_kernel](mini_kernel.md)、[规范修复](spec_fix_release_notes.md)、[volatile 问题](kernel_delay_volatile_bug.md) | 已有仿真与板级记录 |
| A0 | [PS/DDR 校准](a0_zynq_ps_ddr_validation.md) | 历史通过，保留复现路径 |
| A1 | [DDR delay sweep](a1_board_delay_sweep_results.md) | 历史通过 |
| A2 | [PL→HP0→DDR](a2_pl_soc_ddr_validation.md) | 通路已打通 |
| A3/P3-1 | [A3_REPORT](A3_REPORT.md)、[原计划](a3_plan.md) | cache 维护验收 PASS |
| P4/B1–B3 | [mailbox 协议](gp0_mailbox_protocol.md) | READY 与 CoreMark 共存闭环；节流台账在 verify/diag_b1_throttle/ |
| P5 | [DMA 计划/执行记录](P5_DMA_PLAN.md) | 板级 PASS_ALL_RUNS；新 RTL maint800 零回归 |
| P6 | [硬件 CNN](P6_CNN_PLAN.md)、[软件 CNN 基线](cnn_mnist_fpga.md) | 板级 PASS_ALL_RUNS |
| P7 | [P7/P8 共用固件](../sw/apps/cnn_uart_recog.c)、[主 README](../README.md) | UART 识别闭环；演示 UI 在 Windows 工作区 cnn_uart_ui/ |
| P8 | [Fashion-MNIST](P8_FASHION_PLAN.md) | 板级 PASS_ALL_RUNS；精度局限见原记录 |
| P9 | [中断聚合器](P9_IRQ_PLAN.md) | T1–T4 两轮通过；T5 SKIP nokey，不能宣称 GPIO 已实体触发 |

## 板卡、接口与历史资料

- [JTAG 烧写排障](jtag_flashing.md)：现行路径是 Windows xsdb + hw_server:3121，<COM_PORT> 捕获先行。
- [JM1 UART 接线](jm1_uart_wiring.md)。
- [桥接方案比较](ps_pl_ddr3_proposal.md)、[早期 PLAN](PLAN.md)：历史决策依据，不作为最新待办清单。

## 保留与更新规则

1. A3_REPORT.md 保持已验收数据，不复制出多个“最终报告”；其他里程碑使用各自计划的执行记录。
2. 新进展同时更新项目 README、此索引和对应阶段记录；工作区 AGENTS/README 同步指针与资产哈希。
3. verify/ 下的原始证据和失败复盘不得按“旧文件”删除；生成缓存可清，日志须保留。
4. 工程引用的 Windows _archive/legacy_dirs/ 不是垃圾目录，不能拆散或挪动其内部结构。

## 共性排障纪律

- JTAG 走 Windows xsdb + hw_server:3121；<COM_PORT> 捕获先于烧写，JTAG console 仅作辅助。
- Vivado 工程在本地盘符，RTL 可引用 UNC；工程依赖的归档目录不可当垃圾清理。
- 先核对 FSBL/初始化写入者与证据字节数，再定位 PL/PS 层，不凭单次 console 文本下结论。
- DDR 访问先满足 FSBL 门控，DMA/PS 访问写回 cache 数据须遵守维护协议。
