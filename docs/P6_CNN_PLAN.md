# P6 硬件 CNN 推理加速器方案（rv_cnn）

**日期**：2026-12-13　**状态**：进行中（S1 方案 / S2 RTL+仿真 / S3 集成+综合冒烟 / S4 板级验收 / S5 文档收官）
**关联**：docs/cnn_mnist_fpga.md（软件基线与板级黄金数据）、sw/apps/cnn_infer.c（黄金算法）、docs/P5_DMA_PLAN.md（寄存器窗口拦截先例）、AGENTS.md 风险项

---

## 1. 目标与非目标

**目标**
- int8 两层 CNN MNIST 推理的硬件卸载：conv1(1→8,3×3,same) → relu → avgpool2 → conv2(8→16,3×3,same) → relu → avgpool2 → FC(784→10) → argmax
- 与软件 cnn_infer.c **逐位一致**（同累加顺序、同整数位宽、同舍入右移、同钳位）——黄金数据即 P8b 板级实测 SW 输出
- CPU 编程接口：寄存器窗口 0xF000_0080..0x00FF（misc 页空闲区，仿 DMA 先例在 d_* 层截取，demux/BD 零改动）
- 验收：10 张内嵌测试图 logits 逐位比对 PASS ＋ 周期数报告 ＋ 对软件基线（4,706,769 cycles/image）加速比 ＋ 既有配置零回归

**非目标（v1 明确不做）**
- 通用/可编程网络拓扑（硬布线本 MNIST 网；泛化见 §7 v2）
- 并行 MAC 阵列 / DSP48 脉动阵列（v1 单 MAC/拍流水；并行化见 §7）
- DDR 数据通路：权重/激活全在 rv_cnn 私有 BRAM，不依赖 DDR 校准，天然规避「未初始化 DDR 挂死」风险项，也无需 FSBL 魔数门控
- 完成中断（核 irq_ext 已被 UART 占用；轮询 STATUS，与 DMA/cache-maint 纪律一致）
- PS 侧触发（mailbox 扩展，后议）

## 2. 现状盘点（本次调研取证）

| 事实 | 依据 |
|---|---|
| 软件基线：板级 10/10 正确，4,706,769 cycles/image ≈ 94.1 ms @50MHz，CPI≈2.78、64% 周期等访存 | docs/cnn_mnist_fpga.md §1/§3/§6 |
| 算法语义：rshift_round(x,s)=(x+(1<<(s−1)))>>s；sh1=SW1+INPUT_SHIFT−SA1=9、sh2=SW2+SA1−SA2=9、sh3=SW3+SA2−SA3=7；pool 为 sum>>2 舍入；conv 后 ReLU 钳位 [0,127]；FC 不钳位 | sw/apps/cnn_infer.c |
| 累加顺序（逐位一致性约束）：conv1 tap 行主序 0..8；conv2 c 外层、tap 内层；FC i 升序；pool TL,TR,BL,BR。全部 int32 串行累加 | 同上 |
| 输入量化：CPU 侧预移位 in_buf[i]=px[i]>>1 ∈[0,127]（INPUT_SHIFT=8 已折进 sh1），HW 各层操作数通路统一为 int8 | 同上＋cnn_weights.h defines |
| 权重规模：w1=72B b1=8×i32 w2=1152B b2=16×i32 w3=7840B b3=10×i32，blob 共 9,200 B；bias 偏移全部字对齐 | sw/apps/cnn_weights.h |
| 测试向量：10×784 px＋labels＋参考 logits 已内嵌固件（自 P8b 未变更，git log 核实） | sw/apps/cnn_test.h |
| 寄存器窗口外设先例：rv_dma 占 0xF000_0060..7C；cache FSM DC_IDLE 内联截取；reg_req 单拍脉冲无独立握手；cfg_we 要求 be==4'hF；busy 期间配置写忽略 | rtl/bus/rv_dma.v、riscv_soc.v L269-272/L485-497 |
| misc 页译码到 0x50 为止；0x54/58 cache-maint；0x60..7C DMA；**0x80..FF 空闲** | rv_axi_lite_misc_slv.v localparam 表 |
| 主 BRAM 口 B 已有双用户 mux（slv 优先/DMA 空闲拍）；rv_cnn 私有存储，不占主 BRAM 口 | rv_bram_port_mux.v、riscv_soc.v L1060-1080 |
| 资源余量（XC7Z020）：LUT 6.11% / FF 2.69% / RAMB36 11.43% / DSP48E1 5.45% | docs/PLAN.md 实现结果表 |
| 仿真基建：sim/Makefile VCS 目标（core/soc/dump/mb/ddrpath/dma）＋ scripts/run_sim.sh 统一入口 | sim/Makefile |

**吞吐预期**：单图 MAC 总数 = conv1 8×784×9 + conv2 16×196×72 + FC 10×784 = 290,080。单 MAC/拍流水＋每输出像素 ~2 拍开销，估算 ~323K cycles/image ≈ 6.5 ms @50MHz，对软件基线加速比 ~14.6×；**实测 332,446 cycles/image ≈ 6.6 ms，引擎加速比 14.15×（端到端含灌入与 UART 打印 6.10×），见 §8 执行记录**。

## 3. 架构设计

新增 rtl/accel/rv_cnn.v ＋ riscv_soc.v 布线改动（~15 行）。a2_top/fpga_top 端口不变，BD 零改动，主 BRAM 零改动。

### 3.1 形态
- 自包含推理引擎：私有 wmem（权重+bias，2,304 字）＋ amem（激活，4,096 字），Vivado 推断 BRAM，无外部存储端口、无总线主口
- 单 MAC/拍流水线：寄存读双存储＋一拍预取（第 k 拍呈现 tap k+1 地址、乘加 tap k 数据），稳态 1 MAC/cycle
- 逐位一致纪律：严格按 cnn_infer.c 的累加顺序与整数位宽（int32 串行累加，不做并行加法树——避免溢出路径分歧），rshift_round 硬件化为 (acc+half)>>>sh，conv 后钳位 [0,127]
- 隐式 padding：conv 边界 tap 按坐标有效性 mux 为 0，不实化 pad buffer（省 2 KB 与一个拷贝阶段）

### 3.2 寄存器窗口 0xF000_0080..0x00FF（wi = reg_off[7:2]，基址 0x80）

| offset | 名称 | 访问 | 说明 |
|---|---|---|---|
| 0x80 | CTRL | W/R | W: [0]=GO　[1]=CLR_IN（输入计数清零重灌）　[2]=CLR_WT；R: 0 |
| 0x84 | STATUS | R | [0]busy　[1]done（粘滞，下次 GO 清）　[2]err　[7:4]err_code |
| 0x88 | CYCLES | R | 引擎活动周期数（RUN 递增，done 后冻结） |
| 0x8C | IN_CNT | R | 输入缓冲已灌字节数（0..784） |
| 0x90 | IN_DATA | W | 每字追加 4 像素（LSB first），自动递增；busy 期间忽略 |
| 0x94 | WT_CNT | R | 权重 blob 已灌字节数（0..9200） |
| 0x98 | WT_DATA | W | 每字追加 4 字节（LSB first）；busy 期间忽略 |
| 0x9C | DBG_PTR | R/W | 调试窥探：[13]=0 amem / 1 wmem，[12:0]=字偏移 |
| 0xA0 | DBG_RDATA | R | DBG_PTR 处 32 位读（busy 时返 0；写指针后隔 ≥1 拍再读，独立总线事务天然满足） |
| 0xA4..0xC8 | LOGIT[0..9] | R | int32 logits（done 后有效；logit_q 寄存器阵列镜像） |

err_code：**1**=输入未灌满（IN_CNT≠784）　**2**=权重未灌满（WT_CNT≠9200）　**3**=busy 中 GO　**4**=流式寄存器非全字写（be≠4'hF）
GO 校验优先级：busy(3) > 输入(1) > 权重(2)。GO 被接受当拍清 done/err、CYCLES 清零、running 置位。

### 3.3 权重 blob 布局（9,200 B；固件按此顺序经 WT_DATA 灌入，LSB-first 字节序）

| 区 | 偏移 | 大小 |
|---|---|---|
| w1（int8×72） | 0x0000 | 72 B |
| b1（int32×8 LE） | 0x0048 | 32 B |
| w2（int8×1152） | 0x0068 | 1,152 B |
| b2（int32×16 LE） | 0x04E8 | 64 B |
| w3（int8×7840） | 0x0528 | 7,840 B |
| b3（int32×10 LE） | 0x23C8 | 40 B |

bias 偏移全部字对齐（整字读）；conv1 权重流字节不对齐（9 B/filter），由通用字节指针取数（字地址＋lane 提取）覆盖。

### 3.4 amem 激活布局（字节偏移，相对 amem 基址）

| 区 | 偏移 | 大小 | 内容 |
|---|---|---|---|
| IN_BUF | 0x0000 | 784 B | 28×28 输入 int8（CPU 侧已完成 px>>1 预移位） |
| A1 | 0x0400 | 6,272 B | conv1 输出 8×28×28 int8 |
| P1 | 0x2100 | 1,568 B | pool1 输出 8×14×14 int8 |
| A2 | 0x2800 | 3,136 B | conv2 输出 16×14×14 int8 |
| P2 | 0x3500 | 784 B | pool2 输出 16×7×7 int8 |
| LOGITS | 0x3900 | 40 B | 10×int32（同时镜像 logit_q） |

层间读写分区纪律：每层「读区 ≠ 写区」（conv1 读 IN_BUF 写 A1；pool1 读 A1 写 P1；conv2 读 P1 写 A2；pool2 读 A2 写 P2；FC 读 P2 写 LOGITS），单读口无冲突；流式灌入写只在 idle 发生。

### 3.5 FSM 与周期预算
- 状态链：S_IDLE → S_C1 → S_P1 → S_C2 → S_P2 → S_FC → S_DONE → IDLE（done 粘滞、cycles 冻结）
- 每输出像素 = bias 装载 1 拍 ＋ N-tap MAC 流水 ＋ epilogue 1 拍 ≈ N+2 拍；pool ≈ 6 拍/输出
- 估算：conv1 6,272×11≈69K；pool1≈9.4K；conv2 3,136×74≈232K；pool2≈4.7K；FC 10×786≈7.9K → **~323K cycles/image ≈ 6.5 ms @50MHz（实测 332,446/图，偏差 +2.9%，见 §8）**
- 确定性：周期数只依赖拓扑不依赖数据 → 10 张图 CYCLES 必须完全相等（TB 硬断言）

### 3.6 riscv_soc.v 集成（~15 行）
- cnn_win_hit = (d_addr[31:8]==24'hF00000) && d_addr[7:0]∈[0x80,0xFF]，与 dma_win_hit 并列声明
- cache FSM DC_IDLE 增加 cnn 读/写两分支（仿 DMA 同形：读回组合 rdata、写单拍 ack 防挂死）
- u_cnn 实例化：reg_req = d_req && cnn_win_hit，其余端口仅 clk/rst_n
- demux/misc_slv/BD/主 BRAM/cache 主路径零改动

## 4. 验证计划

### 4.1 单元 TB（tb/accel/tb_cnn.v，make cnn）
- 黄金来源纪律：权重/测试向量由 scripts/gen_cnn_tb_hex.py 从 sw/apps/cnn_weights.h / cnn_test.h 解析生成 tb/accel/golden/*.hex（blob 按 §3.3 布局拼接）；golden logits 取 P8b 板级实测 SW 输出（docs/cnn_mnist_fpga.md §3）——HW 复刻同一算法/顺序/舍入，预期**逐位一致**
- T1 复位默认值与寄存器回读（STATUS/计数/CYCLES/LOGIT 全清）
- T2 错误路径：空输入 GO→err1；空权重 GO→err2；busy 中 GO→err3；流式寄存器非全字写→err4 且计数不变
- T3 图 0 端到端：10 logits 逐位比对＋CYCLES 合理区间（200K..600K）＋done 粘滞＋CLR_IN 重灌
- T4 图 1..9 逐位一致＋十跑 CYCLES 完全相等（确定性断言）
- T5 运行中途复位恢复：run 中拉 rst_n → 回 idle、计数清零 → 干净全跑通过
- T6 调试窥探：wmem/amem/logits 区抽查（权重首字、灌入像素、logits 镜像）
- 回归纪律：除 RESULT 行外 grep 运行日志 ERROR/FATAL（仿 tb_dma）

### 4.2 集成与综合冒烟（S3）
- simv_soc 回归（make soc）确认既有 SoC 路径零影响
- Vivado 综合冒烟：rv_cnn 语法/资源/时序第一防线（AGENTS.md 教训：实例端口尾逗号类缺陷只在综合暴露）

### 4.3 板级验收（S4，多跑纪律）
- 固件 sw/apps/cnn_hw_demo.c：灌权重 blob → 逐图（预移位打包→GO→轮询→读回）→ 对嵌入参考 logits 双通道比对（±1 容差＋argmax）→ 打印 cycles/image 与加速比
- 判据：10/10 argmax 正确＋HW-SW logits 偏差 ≤1＋≥2 次独立跑＋（建议）maint800 配置重建零回归
- CNN demo 不经 DDR，无需 FSBL 魔数门控；仍沿用标准烧写流程（先开 <COM_PORT> 捕获再冷启动烧写）

## 5. 分阶段执行
- **S1** 方案（本文档）
- **S2** RTL ＋ 生成器 ＋ 单元 TB 仿真 PASS（本会话）
- **S3** riscv_soc.v 集成 ＋ simv_soc 回归 ＋ Vivado 综合冒烟
- **S4** 固件 ＋ 构建 ＋ 板级验收（多跑）
- **S5** 文档收官：README/AGENTS/BUILD_NOTES 同步＋提交链（feat(rtl) → feat(sw) → test(p6)）

## 6. 风险与缓解

| 风险 | 缓解 |
|---|---|
| 逐位一致性失败（负数舍入右移语义） | TB 以板级 SW logits 为黄金；若现系统性 ±1 先查 rshift_round 负数路径（(x+half)>>>s 算术右移） |
| 存储读写同拍冲突 | 层间读写分区（§3.4）；流式写仅 idle；DBG 窥探 busy 时门控返 0 |
| 时序（50 MHz 乘法＋地址生成组合路径） | 单个 8×8 乘＋int32 加，远简于核内 mul/div；综合冒烟第一防线 |
| 资源超配 | 估算 ~7 RAMB36 当量＋<4K LUT，余量 >85% |
| 回归风险 | 窗口截取为独立分支，不触碰 cache FSM 主路径；simv_soc 全回归兜底 |

## 7. v2 展望（未启动）
- 并行 MAC banks（P=4/8）＋激活多 bank 复制：conv 时间 ÷P
- 行缓冲（line buffer）卷积：消除每输出像素的流水填充开销
- mac 自定义指令扩展（RISC-V custom opcode，CPU 侧细粒度卸载）
- 描述符驱动的泛化引擎（任意 C_in/C_out/K/H/W）
- mailbox 扩展 PS 侧触发

## 8. 执行记录（2026-12-13 板级验收 PASS_ALL_RUNS）

### 8.1 S1/S2 单元级（tb_cnn，commit `04b6aad`）
- 黄金来源：weights_blob/test_px 取自 sw/apps/cnn_weights.h・cnn_test.h；golden_logits＝docs/cnn_mnist_fpga.md §3 板级实测 SW 输出（100×int32）；vs Python 参考（cnn_test.h 内嵌值）交叉核对 max dev=1（池化舍入路径差异，见 cnn_mnist_fpga.md §3）。
- 结果：`[CNN_TB] RESULT: PASS`；T1-T6 全过；logits BIT-EXACT (10/10) × 11 跑（10 图＋中途复位恢复跑）；CYCLES=332,446/图十跑完全相等（数据无关确定性成立）。
- RTL 历经三轮修复（F1-F11，锚点断言＋原子写补丁）：F7/F8 流式写索引位宽（wt_cnt[11:2]→[13:2]，致命回绕）、F9/F10 conv tap ky 递增分支缺失、F11 prod_now 未屏蔽操作数。

### 8.2 S3 SoC 集成（commit `2a622f1`）
- riscv_soc.v +31 行三处（窗口译码／cache FSM DC_IDLE 分支／u_cnn 实例化）；make soc 回归 PASS（test_basic，cycles=600）。
- Vivado 综合冒烟：OOC design_1_soc_0_0_synth_1＋顶层 synth_1 均 Complete!，TOP_ERR=0；rv_cnn 集成后 5,658 cells，wmem_reg→BRAM 4K×32，DSP 乘法器 (A:0xc4)*B 推断成功。

### 8.3 S4 固件＋bit（commit `3678f04`）
- sw/apps/cnn_hw_demo.c：text=31,784 B／bss=4（blob 经 blob_byte() 分段即时拼装，不复制大数组）；out/cnn_hw_demo.hex md5 `b5682e6a4c3f3d860091e9e5aeda77af`。
- p6_cnn.bit：READMEM_OK=1 BAD=0（readmem 指向 cnn_hw_demo.hex），IMPL write_bitstream Complete!，WNS=+0.654／WHS=+0.063；md5 `3E3410AA2EAA974476199A4E56AC45E8`。

### 8.4 板级验收（编排 scripts/p6_board_accept.ps1，证据 `evidence/p6_cnn_20261213_210304/`）
- 纪律：hw_server 新鲜度重启 → capture-first（<COM_PORT>）→ 冷启动（fsbl_v11 载体；demo 不经 DDR，无 FSBL 魔数门控依赖）→ 自适应轮询 RUN_PASS/CNN_HW_DONE → 判定解析。
- 结果：**PASS_ALL_RUNS（2/2 跑）**。每跑：WT_CNT=9200/9200；10/10 argmax 正确；逐图 CYCLES=332,446 完全相等；引擎加速比 14.15×（4,706,769→332,446）；端到端墙钟 771,592 ticks/image → 6.10×（含阻塞式 UART 打印开销 ~440K cyc/image，调试输出为主）。
- logits 证据链：HW 输出与 §3 板级实测 SW 输出 **100/100 分量逐位一致**；固件运行时参考通道为 Python 参考（cnn_test.h），其 ±1 偏差（36/100）是文档在案的 C 侧 vs Python 池化舍入路径差异，与 HW 正确性无关。

### 8.5 资产清单
- 仓库：rtl/accel/rv_cnn.v、tb/accel/{tb_cnn.v,golden/}、scripts/gen_cnn_tb_hex.py、sim/Makefile cnn 目标、sw/apps/cnn_hw_demo.c、sw/lib/soc.h SOC_CNN_* 宏、verify/p6_cnn/（BUILD_NOTES＋编排镜像＋证据摘要/UART 日志）。
- 工作区：p6_cnn.bit、a3_sw/cnn_hw_demo.hex、evidence/p6_cnn_20261213_210304/、scripts/p6_board_accept.ps1。
