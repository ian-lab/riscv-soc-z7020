# P8 Fashion-MNIST 计划（docs/P8_FASHION_PLAN.md）

状态：S0 勘察完成，待 S1。日期 2026-12-13。前置：P6 硬件 CNN、P7 UART 链路均已板级验收。

## 1 目标
在不动数字基线的前提下，让板卡硬件 CNN 识别 Fashion-MNIST 十类服饰图；浏览器面板增加
「图片上传」入口与数字/时尚双模式标签表。验收口径见 §5。

## 2 S0 勘察事实
- BRAM 几何：rtl/soc/rv_bram_dp.v = WORDS 16384 x 32b = 64 KB，固件镜像唯一载体。
- 当前足迹（cnn_uart_recog.hex 构建）：text 28,416 + bss 1,036 + rodata（权重 blob 9,200 +
  自测图 10x784=7,840 + 字符串等）约 47 KB；余量约 17 KB。
- 双模型共存增量 = 新 blob 9,200 + 新自测图 7,840 = 17,040 B > 余量 => 否决 BRAM 内双模型。
- 固件结构：sw/apps/cnn_uart_recog.c 以 blob_byte() 六段拼装 rodata 数组灌权重（WT_DATA 流式），
  CMD_TEST 用 cnn_test_px[] 内嵌自测图；权重布局偏移 W1=0/B1=72/W2=104/B2=1256/W3=1320/B3=9160。
- 训练侧：mnist/train_cnn.py load_data() 硬编码 MNIST gz 名；quantize() 经 qshift_float 自动求
  定点移位；fixed_forward() 为 int8 参考实现；export_headers() 产出 cnn_weights.h/cnn_test.h。
- 网络：WSL 出口可达（经代理）；storage.googleapis.com/cvdf-datasets/mnist 的 fashion-mnist
  文件名 404，S1 需探测替代源（zalandoresearch github raw、zenodo 等）。

## 3 架构决策
- D1 独立 bit：编译期 -DFASHION_MODEL 切换头文件对（cnn_weights_f.h/cnn_test_f.h）、标签表、
  banner 文案；产物 p8_fashion.bit + 对应 hex。数字基线 hex/bit 原样保留，零回归风险。
- D2 浏览器双模式：纯前端模式开关（数字/时尚），影响 EXPECT_LABELS 表与上传图预处理分支；
  协议帧格式不变（I/T/E 沿用）。板卡自测向量随模型走，始终自洽。
- D3 上传预处理分支：数字模式沿用画布+MNIST 风格归一化；时尚模式走「整图方形居中裁剪 ->
  灰度 -> 28x28 缩放」（不做 bbox 缩放），极性按训练约定校验后发送。
- D4 未来选项（非本期）：权重经 UART 流式热换装（9,200 B @115200 约 0.8 s）灌入 DDR 缓冲，
  实现免烧写换模型；列为 P9 候选，需先解决 DDR 依赖与门控时序。

## 4 阶段拆分
- S1 数据与训练：探测镜像下载 fashion-mnist idx 四件套；train_fashion.py（数据集参数化 +
  极性校验 + 类别名表）；训练 + quantize 自动移位；fixed_forward 测试集准确率目标 >= 80%
  （文献简单 CNN 约 85-88%，本拓扑两层预期偏低，诚实记录）；导出 fashion 头文件；
  c_harness 跑内置向量 argmax==label 全过。
- S2 固件与构建：cnn_uart_recog.c 加 -DFASHION_MODEL 分支（头文件/标签/banner）；构建配方
  产出 p8_fashion.hex/bit；硬校验 READMEM_OK=1 BAD=0 + write_bitstream Complete!；上板冷启动
  自测 T0-T9 10/10；CLI 发 fmnist t10k 抽样若干图核对 pred。
- S3 浏览器入口：上传按钮 + 模式开关 + 时尚标签表 + 上传预处理分支；node --check 与提取函数
  单测复跑；端到端用户真实照片演示记录。
- S4 收官：验收台账（自测/抽样/照片记录）、README 与 AGENTS.md 同步、仓库提交链整理。

## 5 验收标准
- 板级：p8_fashion.bit 冷启动自测 10/10（SELFTEST_PASS），三路证据口径沿用 auto_accept。
- 抽样：t10k fashion 至少 20 图 CLI 批量，pred 命中率记录在案（不设硬性阈值，诚实报告）。
- 演示：用户真实照片 >= 3 张端到端识别记录（截图或日志）。
- 零回归：数字基线 p7_uart_cnn.bit 行为不受影响（不重烧即不验证；如重烧须复跑既有验收）。

## 6 风险与非目标
- 准确率风险：小拓扑对服饰类上限有限；若 < 75% 考虑加大 FC 前池化层数（需 RTL 泛化，另立项）。
- 极性风险：fashion-mnist 原始像素极性须与训练约定一致，S1 用直方图对照 MNIST 样本校验。
- 镜像风险：官方源 404，备选源逐一探测并记录 md5。
- 非目标：多目标检测、颜色语义、整段文字、照片级大模型（见会话讨论三档边界）。

## 7 执行记录（2026-12-13 SH_C2 根因修复与板级 PASS_ALL_RUNS）

### 7.1 S2 首跑 FAIL 与根因诊断
- 现象：冷启动自测 T9 错判（pred=2，expect=4）；t10k 抽样 15/20。
- 根因：rv_cnn.v 硬编码 `SH_C2=9`，按 MNIST 的 (SW2+SA1)-SA2 = 7+5-3 调校；fashion 核尺寸不同，
  需 7（(SW2+SA1)-SA2 = 6+5-4）。conv2 重量化多移 2 位 → FC logits 失真（权重项缩 4 倍而偏置项 qb3 不缩）。
- 证据链（纯 Python 模拟硬件流水线，脚本 .workbuddy/p8_staging/t9_*.py）：
  1. HW 配置（SH_C1/C2/C3/P = 9/9/7/2）模拟 == 板卡 T9 logits 逐位一致 [-12,-16,2,-20,2,-30,0,-40,-16,-34]；
  2. 正确移位（9/7/7/2）＋舍入输入 == cnn_test_f.h 参考逐位一致 [-43,-60,2,-80,15,-118,-3,-166,-61,-135]；
  3. 板级语义（正确移位＋截断输入）抽样预测 14/20，miss 集合 {2500,4500,6000,6500,7500,9000} 与板上两轮逐图一致。
- 其余常数两模型通用：C1=9、C3=7、P=2 均吻合，仅 SH_C2 不同。
- 输入舍入差异：软件参考 (px+1)>>1 vs 固件/TB px>>1 截断 → max dev ±4 logits，argmax 不受影响
  （修正移位下截断输入自测仍 10/10）。

### 7.2 修复与资产
- rtl/accel/rv_cnn.v：SH_C2、RND_C2 各以 `ifdef FASHION_MODEL 块包裹（fashion：SH_C2=7 / RND_C2=64；
  默认分支保持原值 9/256），纯插入 diff（+9 行），无 define 时语义与原完全相同（MNIST 零回归可论证）。
- TB 资产：scripts/gen_cnn_tb_hex_fashion.py（自包含生成器，内置锚点断言：A=HW 配置模拟==板卡采集值，
  B=正确配置 argmax==labels 10/10）→ tb/accel/golden_fashion/{weights_blob,test_px,golden_logits}.hex。
- sim/Makefile：新增 $(SIM)/simv_cnn_fashion（VCS +define+FASHION_MODEL）与 cnn_fashion 目标。
- 构建配方（工作区侧）：build_scripts/a3_coremark_build.tcl 增加 env-gated FASHION_BUILD 注入——
  sources_1 verilog_define lappend FASHION_MODEL=1 ＋ synth_1/design_1_soc_0_0_synth_1 STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS
  `-verilog_define FASHION_MODEL=1`（catch 包裹，打印 MORE_OPTS_SET/SKIP）。

### 7.3 验证矩阵
| 项目 | 结果 |
|---|---|
| make cnn_fashion | PASS，10 图 BIT-EXACT，cycles=332446/图不变 |
| make cnn（MNIST 零回归） | PASS |
| Vivado 构建 | OOC runme.log 与顶层 synth 命令均含 -verilog_define FASHION_MODEL=1；readmem p8_fashion.hex 成功；DRC 0 Errors；write_bitstream Complete!（~6 min） |
| p8_fashion.bit | md5 D5A4751878C83AD9971692A1E35EF291（4,045,676 B）；旧缺陷版归档 _archive/bits/p8_fashion_shc2bug.bit（md5 99CE5E4D51455B25224CB7C8974AFED1） |
| 板级验收 | PASS_ALL_RUNS：RUN1/RUN2 各 banner ✓、自测 10/10 SELFTEST_PASS、抽样 14/20 两轮逐图一致、ALL=True（编排 scripts/p8_board_accept.ps1，证据 evidence/p8_fashion_20261213_233020/） |

### 7.4 全量复核（t10k 10k int8）
- acc = 0.8126（n=10000，耗时 3584.4 s）。
- 逐类 recall：T-shirt 0.9350｜Trouser 0.8630｜Pullover 0.9110｜Dress 0.9130｜Coat 0.3500｜
  Sandal 0.9130｜Shirt 0.4280｜Sneaker 0.9880｜Bag 0.9410｜Ankle boot 0.8840。
- 弱类背景：全量 recall Coat 0.35 / Shirt 0.428（经典上装混淆），T9 label=4(Coat) 最脆弱。
- 抽样 14/20 vs 修复前 15/20：n=20 小样本波动（idx=9000 受输入截断噪声翻转），官方口径以全量 81.26% 为准；
  §5 对抽样只记录不设阈值。

### 7.5 遗留与下一步
- S3 浏览器入口（上传按钮＋模式开关＋时尚标签表 [9,2,1,1,1,4,6,5,7,4]＋上传预处理分支）未启动。
- 权重 UART 流式热换装（§3 D4）仍为 P9 候选。
