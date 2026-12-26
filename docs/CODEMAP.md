# 代码地图与维护边界

更新：2026-12-14。整理不重排现有 RTL/TB/固件路径，避免破坏 Vivado XPR、filelist 与文档引用。

| 路径 | 职责 / 主要入口 |
|---|---|
| rtl/core/ | RV32IM 流水核、CSR、执行单元；P9 不修改核 CSR 架构 |
| rtl/bus/ | AXI4-Lite 互连、主从桥、DDR 仲裁、rv_dma、BRAM 口复用 |
| rtl/periph/ | UART、CLINT、GPIO、GP0 mailbox、rv_irq_agg |
| rtl/soc/ | riscv_soc 集成/cache、rv_bram_dp、a2_top 板级 DDR 入口 |
| rtl/accel/ | rv_cnn；FASHION_MODEL 只切换对应量化参数 |
| rtl/dbg/ | JTAG 调试路径 |
| sw/boot/ | crt0.S、link.ld；启动/陷阱入口与内存布局 |
| sw/lib/ | soc.h、trap.c、UART/printf/string 等公共运行时 |
| sw/apps/ | 应用、cnn_weights*.h / cnn_test*.h 模型唯一源、.srcs 多文件清单 |
| sw/coremark/ | CoreMark 与板级移植 |
| tb/ | core/bus/soc/accel 定向验证及 golden 数据 |
| sim/Makefile | 编译/仿真目标；scripts/run_sim.sh 为环境包装入口 |
| scripts/ | 固件构建、黄金生成、回归、FSBL 配方；Windows PS1 在 Windows 调用 |
| fpga/ | 器件约束、PS 初始化与历史板级流程 |
| tools/ | 工具集；历史 USB 路径保留但不替代 Windows 现行烧写纪律 |
| verify/ | 各阶段验收配方、原始日志与复盘，不当作缓存删除 |
| docs/ | 文档导航和阶段执行记录 |
| out/、sim/build/ | ignored 可再生产物；清理仅删除明确编译缓存，保留仿真日志/golden |

## 模型唯一源

sw/apps/cnn_weights.h、cnn_weights_f.h、cnn_test.h、cnn_test_f.h 是固件和黄金生成器使用的唯一模型头文件。
原 sw/lib/ 同名副本已逐字节/哈希比较后删除；应用 quoted include 首先解析源文件所在目录。
更换模型时更新 sw/apps/ 并按 P6/P8 约定重生成黄金数据和回归，禁止同时维护两份权重。

## 活跃命令

```bash
bash scripts/build_sw.sh <app> [GCC_FLAGS...]
bash scripts/run_sim.sh soc APP=irq_demo
bash scripts/regress.sh
bash scripts/run_sim.sh dma
bash scripts/run_sim.sh cnn
bash scripts/run_sim.sh cnn_fashion
```

板级 hex 指针当前为 Windows a3_sw/irq_demo_brd.hex。更换应用前必须同步 rv_bram_dp.v 与 HEXNAME；
构建通过不等于上板通过。Windows 载波/FSBL、模型输入、UI、证据与工程目录由工作区 README 管理。
