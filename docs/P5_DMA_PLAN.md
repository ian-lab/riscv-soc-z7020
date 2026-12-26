# P5 DMA 引擎方案（rv_dma + DDR 通路仲裁）

**日期**：2026-12-13　**状态**：已实施并验收（S2 `c62ecbf`；S3 板级 PASS_ALL_RUNS `f513dd0`；S4 零回归 PASS 2026-12-13）
**关联**：docs/A3_REPORT.md（延迟基线）、docs/gp0_mailbox_protocol.md（门控纪律）、AGENTS.md 风险项

---

## 1. 目标与非目标

**目标**
- CPU 可编程块搬移引擎：DDR↔BRAM、DDR→DDR 三方向
- 经仲裁器共享现有 m_ddr_* 单拍 HP0 通路，用多笔 outstanding 流水线化隐藏往返延迟
- 复用 P3-1 cache flush/invalidate 作为一致性纪律（不新造一致性硬件）
- 验收：功能 CRC PASS ＋ 吞吐报告 ＋ 对 CPU memcpy 基线加速比 ＋ 既有配置零回归

**非目标（v1 明确不做）**
- 真 INCR burst（需 BD 手术，见 §7 v2 展望）
- PS 侧触发 DMA（mailbox 扩展，后议）
- 字节/半字粒度（仅字对齐；strb 恒 4'hF）
- 完成中断（核 irq_ext 已被 UART 占用，OR 入会混 cause code；v1 轮询 STATUS，与 cache-maint 纪律一致）
- 自动 flush/invalidate 钩子（手动顺序规则＋文档化，demo app 演示完整序列）

## 2. 现状盘点（本次调研取证）

| 事实 | 依据 |
|---|---|
| m_ddr_* 在 BD 内**直连 S_AXI_HP0，无转换器**；唯一 axi_protocol_converter 是 GP0 路径的 gp0_conv_0 | design_1.bd nets `soc_0_m_ddr_awaddr → ps7_0/S_AXI_HP0_AWADDR` |
| rv_ddr_slv.v / a2_top.v 注释里「经 axi_protocol_converter」表述**已过时**，S4 一并修正 | 同上 |
| HP0 突发信号全部常量绑死：AWLEN/ARLEN=0、AWBURST、AWSIZE、AWID/ARID/WID、WLAST 等由 xlconstant 网络驱动（c0_4/c1_2/c2_3/c0_6/c1_1） | design_1.bd L1043-1100 |
| ⇒ 现硬件结构上严格**单笔、固定 ID**；同 ID ⇒ 响应必按序返回 | 推论 |
| rv_ddr_slv 严格串行（≤1R+1W 在途），握手即撤语义成熟 | rtl/bus/rv_ddr_slv.v |
| 地址映射：SoC 0x4xxx_xxxx − 0x3000_0000 → HP0 0x1xxx_xxxx（rv_ddr_slv 内完成） | 同上文件头 |
| BRAM 真双端口：口 A 取指，口 B 现由 rv_axi_lite_bram_slv **独占**（jtag_dbg 不占口 B） | riscv_soc.v L652/L905、grep b_addr |
| D-cache 仅缓存 0x4xxx（旁路魔数页 0x4000_0xxx）；flush/invalidate 寄存器 0xF000_0054/58 已在 | riscv_soc.v L309-348 |
| misc 页 0x50 之后空闲（misc_slv 只译码到 0x50） | rv_axi_lite_misc_slv.v localparam 表 |
| 延迟基线：DDR 读 ~23–28 周期/访问、写 14–26（串行微基准，含循环开销） | A3_REPORT §5.1 |
| 构建：Vivado 工程流程＋BD 包裹（a2_bd.xpr，top=design_1）；P4 有 tcl BD 手术先例 | fpga/tcl/a2_impl.tcl、build_scripts/p4_bd_*.log |
| 门控纪律：FSBL 魔数 0x600DCAFE @ SoC 0x4000_00F0，固件轮询后才开工 | mb_coremark_gate.c |
| 核中断输入仅 irq_timer(clint)/irq_ext(uart) | riscv_core.v L38-39 |

**吞吐预期**：CPU 串行搬移 ≈ 4B/(读+写+循环) ≈ 3–4 MB/s 量级；DMA 以 RD_CAP=4 outstanding
流水线化后，若 HP0 接受多笔在途，理论可到 10–30 MB/s 量级（受单拍事务接受率限制）。
具体数字 S3 板级实测为准；真 burst（v2）再上一个台阶。

## 3. 架构设计

新增三个模块＋riscv_soc.v 布线改动。**a2_top/fpga_top 端口不变，BD 零改动。**

### 3.1 rv_ddr_arb.v（~200 行）—— DDR 通路双主仲裁器
- 位置：u_ddr_slv 的 m_* 与顶层 m_ddr_* 之间；DMA 的 DDR 主口也接入
- 两个 owner：ddr_slv（CPU 侧）、dma；读/写通道各自独立轮转仲裁
- **所有权 FIFO 路由**：AR 握手压入 owner 位，共享口 R 握手弹出并把 rdata/rresp/rvalid
  路由回对应 owner；写通道同理（AW+W 成对授权，B 按弹出路由）。固定 ID ⇒ 按序 ⇒ FIFO 正确
- owner 流控：ddr_slv 维持现有串行（≤1R+1W）；DMA 上限 RD_CAP=4 读 / WR_CAP=2 写在途
  （parameter，可退化为 1 做降级预案）；FIFO 深度 = cap 之和
- DMA 非活动时共享口为纯 mux 直通，不增加任何逻辑（回归风险最小化的关键性质）

### 3.2 rv_dma.v（~250 行）—— 寄存器堆＋搬移 FSM
寄存器窗口 **0xF000_0060..0x007C**（misc 页空闲区，demux 不动）：

| offset | 名称 | 访问 | 说明 |
|---|---|---|---|
| 0x60 | CTRL | W | [1:0]=DIR（00=DDR→BRAM，01=BRAM→DDR，10=DDR→DDR）；[2]=GO（写 1 启动，完成硬件自清）；busy 期间写入忽略 |
| 0x64 | SRC | W/R | 源地址（SoC 视图，字对齐） |
| 0x68 | DST | W/R | 目的地址（字对齐） |
| 0x6C | LEN | W/R | 字节数，必须 4 的倍数 |
| 0x70 | STATUS | R | [0]busy　[1]done（粘滞，下次 GO 清除）　[2]err　[7:4]err_code |
| 0x74 | CYCLES | R | 引擎活动周期数（done 后冻结；MB/s 计算用，免 CPU 计时噪声） |
| 0x78 | BYTES_DONE | R | 已完成字节数（进度/看门狗） |

err_code：1=未对齐　2=越界（窗口外）　3=与魔数页 0x4000_0000..0x4000_0FFF 重叠
　　　　　4=busy 中 GO　5=DDR_EN=0 却涉及 DDR 方向

FSM：参数校验 → RUN（ping-pong 双缓冲：写第 i 字的同时发第 i+1 字读请求）→ done。
- 源侧 DDR：经 arbiter 读通道，保持 RD_CAP outstanding；源侧 BRAM：经 bram 口 mux
- 目的侧 DDR：经 arbiter 写通道，WR_CAP outstanding；目的侧 BRAM：经 bram 口 mux
- 完成判据：末笔写 B 返回且全部读数据被消费；复位清空一切状态

### 3.3 rv_bram_port_mux.v（~80 行）—— BRAM 口 B 双用户仲裁
- 用户：bram_slv（CPU 数据通路，优先）与 dma
- **寄存式所有权令牌**，空闲边界才切换；DMA 每次占用至多 1 字即让出
- req/ack 握手式，杜绝组合逻辑双驱动（吸取主桥 ack 竞态教训）
- bram_slv 直通路径零延迟（其 rvalid/rdata 时序不变）；DMA 路径允许 1 拍寄存

### 3.4 riscv_soc.v 布线（~100 行改动）
- u_ddr_slv m_* ↔ rv_ddr_arb ↔ 顶层 m_ddr_*；DMA DDR 主口接 arbiter
- **DMA 寄存器拦截**：在 d_req/d_addr 层加并行分支（addr ∈ 0xF000_0060..7F → rv_dma），
  不触碰 cache FSM（保持其逐字节不变，回归面最小）
- bram_slv b_* 输出与 u_bram 之间插 mux；DMA 接 mux
- DDR_EN=0 时涉 DDR 方向的 GO 拒绝（err_code=5）

## 4. 一致性纪律（复用 P3-1，写入文档＋demo app）

1. DMA **读**某 DDR 区域前，若 CPU 近期写过它：先 flush（0x54 bit0）——否则 D-cache
   脏行对 DMA 不可见，搬到旧数据
2. DMA **写**某 DDR 区域后，若 CPU 随后要读它：先 invalidate（0x54 bit1）——否则 CPU
   命中陈旧 valid 行
3. 魔数页 0x4000_0xxx 不在 cache 范围；DMA 亦以 err_code=3 主动避让
4. demo app 把「填源→flush→DMA→invalidate→校验」完整序列作为验收演示的一部分

## 5. 验证计划

**单元 TB tb_dma.v（VCS，sim/Makefile 加 make dma）**
1. 寄存器行为：GO/busy/拒写/各 err_code
2. 三方向拷贝正确性（图案比对），尺寸 64B..64KB
3. DMA 期间并发 CPU 流量（ddr_slv 侧）：按 owner 投毒数据验证响应路由；双方都完成、
   无死锁；公平性观察（轮转粒度）
4. 边界：未对齐/越界/魔数页/busy 中 GO/传输中复位/背靠背 transfer
5. axi_lite_checker 挂共享口（arbiter 输出 hold 规则合规）

**板级验收（S3）**
- dma_demo.c：魔数门控 → CPU 填 DDR 源 → flush → DMA 三方向 → CRC 校验 →
  打印 MB/s（CYCLES 寄存器）＋对 CPU memcpy 基线加速比
- 判据：全方向 CRC PASS 标记；运行 ≥10s；吞吐表；
  **回归**：新 RTL 重建 a3_cache_maint800 配置，板级复现 ~70.098 iter/s ＋ status 0x2 ＋ 三路 CRC；
  mb_coremark800 抽查可选
- 编排：verify/p5_dma/ 镜像 b3_coexist 结构；auto_accept 包装复用

## 6. 风险与缓解

| # | 风险 | 缓解 |
|---|---|---|
| R1 | HP0 多 outstanding 行为未实测 | TB 保守 responder 先行；RD_CAP=1 降级开关保底 |
| R2 | 响应路由 bug | 所有权 FIFO＋投毒图案＋axi_lite_checker |
| R3 | BRAM 口双驱动 | 寄存式握手 mux，禁止组合共享 |
| R4 | 回归破坏既有验收 | 空闲路径纯 mux；综合 WNS 检查；maint800 板级复跑 |
| R5 | 过时注释（converter 表述） | S4 文档同步一并修正 |
| R6 | Vivado 工程流程 IP cache 坑 | 沿用 a2_impl.tcl 已记录的清理步骤 |

## 7. v2 展望（本次不做）
- **真 INCR burst**：soc_0 m_ddr_* 端口加宽（AWLEN/AWSIZE/AWBURST/AWID/WLAST/RLAST）
  ＋ BD 常量绑改接（P4 手术先例在）；预期再数倍提升。触发条件：v1 实测显示单拍接受率是瓶颈
- PS 侧触发：mailbox payload 扩展，PS 写 DMA 寄存器
- 完成中断：irq_ext OR 入或独立 cause code
- 字节粒度 / scatter-gather 描述符链

## 8. 阶段拆分（遵守 AGENTS.md 长任务拆分纪律）
- **S1（本会话）**：调研＋本方案 ✅
- **S2**：RTL 三模块＋布线＋tb_dma 仿真通过（WSL 仓库写入需审批）
- **S3**：固件 dma_demo＋构建＋板级验收
- **S4**：回归（maint800 重建＋板级复跑）＋文档同步＋提交入库

## 9. 待确认决策（默认值即推荐值，无异议按此执行）
1. v1 范围：三方向＋轮询＋字对齐＋无 IRQ
2. 寄存器窗口 0xF000_0060..0x7F（misc 页空闲区，demux 不动）
3. outstanding cap：RD_CAP=4 / WR_CAP=2，parameter 可调
4. BRAM 侧纳入 v1（而非只做 DDR→DDR）

---

## 10. 执行记录（S4 收官回填，2026-12-13）

- **S2** `c62ecbf`：rv_ddr_arb/rv_dma/rv_bram_port_mux＋SoC 集成＋tb_dma；VCS `make dma` RESULT: PASS
  （cycles=114900），T1-T7 全过；期间修复 RTL 缺陷 5 处（rd_pushed 漏增／go_pulse 吞事件／slot_own 陈旧值／
  双 FIFO 同拍 NBA 覆盖死锁根因／失败 GO 未清 done 粘滞）＋测试设计缺陷 1 处（T6 区域重叠）。
- **S3** 提交链 `ca0aa38`→`205eb34`→`f513dd0`：板级验收 PASS_ALL_RUNS（2/2 跑）。实测 T1 16.71/16.74、
  T2 33.32/33.32、T3 16.60/16.62 MB/s；CPU memcpy 基线 2.82；加速比 5.88x/5.89x；ERRCHK status=0x14
  真硬件生效；三轮 CRC 盐值互异。证据 workspace evidence/p5_dma_20261213_183149/；配方 verify/p5_dma/BUILD_NOTES.md。
- **S4** 零回归：新 RTL 重建 maint800 配置（p5_regress_maint800.bit，md5 2F16AE3CE3D8589C880123CB4F7AD9A7，
  READMEM_OK=1 BAD=0，route 后 WNS=+1.169/TNS=0 与 P5 主构建一致），板级复现 **70.098778 iter/s／
  tick/iter 713,279.2／vs_A2 1.1241×**，CACHE_MAINT status=0x00000002，三路 CRC 0xe714/0x1fd7/0x8e3a，
  validated，11.41s≥10s——硬判据全命中，P5 RTL 下零性能回归。证据 evidence/auto_accept/p5_regress_maint800_20261213-191247/。
- **S4** 文档同步：R5 注释修正（`6a134e6`，rv_ddr_slv/a2_top converter 表述）；dma_demo ROUNDS off-by-one
  cosmetic（`685cbd9`，hex/bit 产物未重生成）；本计划入库仓库 docs/。
