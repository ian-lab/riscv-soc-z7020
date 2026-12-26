# GP0 Mailbox 协议文档（PS ↔ PL 控制面）

状态：C2 安全子集交付物 · 2026-12-13 起草
适用版本：rtl/bus/rv_gp0_mailbox.v（提交 6cf723e 及注释对齐后的工作区状态）

## 1. 定位

邮箱是独立的低速 PS↔PL 控制面，与数据通路（SoC m_ddr → axi_protocol_converter →
S_AXI_HP0 → DDR3）完全分离。用途：PS 侧（FSBL/裸机/调试器）向 PL 侧固件传递
命令、序列号、载荷；PL 侧固件回报状态与活性证据。不承载任何批量数据。

## 2. 地址口径

| 视角 | 基址 | 说明 |
|---|---|---|
| PS 侧（A9/DAP 经 M_AXI_GP0） | `0x4000_0000 + off` | Address Editor 指派：gp0_conv/S_AXI 段位于 ps7_0/M_AXI_GP0 之下，offset 0x40000000、range 64K（build_scripts/c05_assign_addr.tcl）。C0.5 之前无此段指派，PS 访问报 "PL AXI slave ports access is not allowed"。 |
| SoC/核侧（RISC-V 经内部总线） | `0xF010_0000 + off` | demux N=6→7 新增分支，译码条件 a[31:16]==0xF010。 |
| 页内译码 | 仅用地址低 8 位 | GP0 侧为转换器直连单目的地，上位地址透传不参与译码。 |

PS 侧到 PL 的物理链路：ps7_0/M_AXI_GP0 → gp0_conv_0（axi_protocol_converter，
SI=AXI3 / MI=AXI4LITE / ID_WIDTH=12 / TRANSLATION_MODE=2）→ rv_gp0_mailbox g 端口。

**谱系已闭环（2026-12-13）**：a2_rebuild/a2_bd.xpr 实际消费的是工作区
`bd_import_ext/design_1.bd`（XPR L208 `$PPRDIR/../bd_import_ext/design_1.bd`）。
布线后 DCP 网表检查（build_scripts/c05_netlist_chk.log，12/13 00:35）证实硬件实例为
`design_1_i/gp0_conv_0`，内部结构 `gen_axilite.gen_b2s_conv.axilite_b2s`（SI_REG+ar_cmd_fsm），
信号链 ps7 M_AXI_GP0 ↔ gp0_conv_0 ↔ soc_0/gp0 端到端核对无误；地址段
`/ps7_0/Data/SEG_gp0_mailbox OFF=0x40000000 RNG=0x10000`（c05_assign_addr4.log）。
仓库 `fpga/bd/design_1.bd`（axi_conv_0/SI=AXI4/ID_WIDTH=0）曾是未参与构建的陈旧快照，
`a2_rebuild/bd_import/` 同为残留。**已清理（2026-12-13 review 批次）**：快照从仓库移除，
fpga/bd/README.md 留指针与影响面说明（兑现 C3 承诺）；a2_gen_ps7_init.tcl 头部加复用警示。

**硬件忠实仿真配置 = AXI3-SI / IDW=12**：rev7_A 运行与此完全一致
（checks=69 errors=0 PASS，含 S12/S13 跨界突发）；rev7_B（AXI4-SI）亦全绿，
结论对整个不确定性带稳健。

## 3. 寄存器映射

| 偏移 | 名称 | 方向/属主 | 语义 |
|---|---|---|---|
| 0x00 | PS_SEQ_W | GP0 写 / 双方读 | PS 侧序列号，每次广播自增 |
| 0x04 | PS_CMD | GP0 写 / 双方读 | 命令码（MB_CMD_DDR_READY=0xC0DE0100，§5 已冻结 v1） |
| 0x08 | PS_PAYLOAD | GP0 写 / 双方读 | 命令载荷 |
| 0x0C | PL_STATUS | 核写 / GP0 读 | bit0=busy，其余=errcode |
| 0x10 | PL_SEQ_R | 核写 / GP0 读 | PL 侧序列号回写 |
| 0x14 | PL_PAYLOAD | 核写 / GP0 读 | PL 侧载荷回写 |
| 0x18 | MB_ID | 常量 / 双方读 | 0x4D423100（"MB1"）——读回即证明通路真实 |
| 0x1C | PL_HEARTBEAT | 硬件计数 / 双方读 | 自由运行 @clk，不依赖固件的活性证据 |

## 4. 访问规则（实际 RTL 行为，2026-12-13 核实）

- 读：页内偏移 < 0x20 → OKAY (2'b00)；否则 **SLVERR (2'b11)**（两侧相同）。
- 写：属主侧写属主寄存器 → OKAY；跨侧写或越界 → **SLVERR (2'b11)**（让编程错误显形，不做静默吞写）。
  - GP0 侧属主：0x00 / 0x04 / 0x08
  - 核侧属主：0x0C / 0x10 / 0x14
- **编码勘误**：rv_gp0_mailbox.v 头部历史注释写作 DECERR，但代码 L84（bresp）/L85
  （rresp）一直一致驱动 2'b11（SLVERR）。代码自洽且已过板级验收，注释已于
  2026-12-13 对齐代码行为。固件/文档一律按 SLVERR(2'b11) 判定失败响应。
- bresp/rresp 与 bvalid/rvalid 同拍翻转（避免 demux 选通晚一拍违例）。

## 5. 握手协议（B1 于 2026-12-13 冻结，v1）

通用流程：
1. PS 侧：单次 GP0 写序列 `PS_SEQ_W<-n`、`PS_CMD<-命令码`、`PS_PAYLOAD<-载荷`。
2. PL 侧固件：轮询 PS_CMD → 校验 → 执行 → 回写属主寄存器应答 → PS 侧读回确认。
3. 活性兜底：任何一侧可随时读 MB_ID（常量）与 PL_HEARTBEAT（递增）验证通路存活。

**READY 广播 v1 冻结定义**（实现载体：fsbl_ready_v1.elf 验证变体 +
sw/apps/mb_handshake.c；生产 FSBL 变体 fsbl_ready_v12.elf 已并入广播并于 2026-12-13 通过独立板级验收——证据见 §6 B2 条目；载波 bit=mb_handshake_demo.bit）：

| 项 | 值 | 说明 |
|---|---|---|
| 命令码 MB_CMD_DDR_READY | `0xC0DE0100` | PS_CMD；语义"PS 侧初始化完成、DDR 可用" |
| 载荷 v1 | `0x00010000 \| ddr_ok` | 高半字=协议版本 1.x；bit0=PS 侧 DDR 自检通过（g_errs==0） |
| 序列号 | 从 1 起，每次广播自增 | PS_SEQ_W；核侧以同值回显 PL_SEQ_R |
| ACK 常量 | `0x41434B31`（"ACK1"） | 核侧应答成功时写入 PL_PAYLOAD 的值 |
| busy 窗口 | 核侧应答前置 PL_STATUS bit0=1、完成后清 0 | PS 侧经 GP0 读可观察处理窗口 |
| settle 纪律 | FSBL 首次 GP0 访问前 ≥6 s | §6 规约 1；delay 实验系列实测硬要求 |

**并存形态**：魔数（DDR 物理 0x100000F0 ← SoC 侧 0x400000F0 轮询）仍是门 #1
（已验收生产路径）；mailbox READY 为门 #2（确认+参数通道）。两者不互相替代；
魔数退役需另行评估与验收。

## 6. 验证状态（如实区分层级）

### 仿真（VCS，verify/staging/tb_conv_mb_sweep.v）
- rev5（SI=AXI4 配置）与 rev6（SI=AXI3 配置）均 **checks=44 errors=0 PASS**：
  单发读×4 属性变体、流水读保序（rid 0→3）、INCR/WRAP 突发逐拍值、写+回读、
  并发读写、跨侧写拒绝（S10 正向测试：GP0 写 PL_STATUS 期望 SLVERR）、心跳活性。
- TB 测量缺陷修复史（全部为 TB 问题，非 DUT 问题）：posedge 阻塞撤销 valid 与
  DUT 采样竞争（改 NBA）；先发后收漏拍与轮询洞（改 always 块并发捕获）；
  S10 期望错误（按 RTL 实际编码修正）。
- rev7（双配置，2026-12-13）：S12/S13 跨界突发场景全绿——S12：len=3 @0x40000018
  跨 0x20 边界，逐拍 resp=[OKAY,OKAY,SLVERR,SLVERR]、rlast 仅末拍、rid 保持；
  S13：len=15 @0x40000000 完整 64B 行填充模式（8×OKAY+8×SLVERR），16 拍全部完成、
  rlast 仅末拍。两种 SI 配置 checks=69 errors=0 PASS ×2。**结论：链路对突发中途
  错误处理正确，"A9 缓存行填充跨界突发卡死 PL 侧链路"假设在仿真层面排除。**

### 板级（MicroZus-20 / XC7Z020）
- **已证**：DAP 路径 `mrd -force 0x40000018` 读回精确 MB_ID=0x4D423100，
  0x4000001C 心跳两次读取递增（c05_force_probe.tcl / c05_verify_seqw.tcl）。
  PS→PL 读路径在调试器发起时工作正常。
- **未解（wedge）**：A9 核执行的任何单条对 GP0 aperture 的 AXI 事务（读或写）
  永久挂死核心且不可 halt（100% 复现于 pristine 板；仅 power cycle 可恢复）。
  已排除：多读模式、L1 cache 配置本身、ps7_init 生成差异、方向性、转换器 RID
  损坏（硬件无 ID 线）、转换器单读停滞（TB 伪影）、level shifter 未使能
  （c05diag 探针前已执行标准 SLCR 序列）、地址段缺失（C0.5 已指派且 DAP 证实路由）。
  PL 侧链路经双配置仿真洗清（含 rev7 S12/S13 跨界突发：行填充交互假设亦排除，
  且 delay2 板测证实 CPU 侧 D-cache/MMU 均 off——加载本就是单拍非缓存）。

  **延时探针实验记录（2026-12-13）**：
  - v1（500M 单段 settle）：g_diag_step 在 54 s 轮询窗口内恒 0，初疑执行冻结；
    反汇编证实代码生成正确（mrc→存 sctlr→栈上循环→标记→首载）。
  - v2（分块标记 0x100+v，每 10M 迭代一块）：标记稳定推进（POLL0=0x100 →
    POLL29=0x120，3 s 自由运行再 +2）——**核心存活、无冻结**。实测速率
    ~6-10M iter/s ⇒ 500M 需 ~85-90 s，超出 v1 窗口 ⇒ v1 异常 = 循环未跑完，
    既非冻结也非 wedge。附带观察：PS CPU 有效速度远低于标称值（疑 ps7_init
    手工调谐副作用；后期更正：证实为间歇性节流 episode，见 §6 开放项 (a)）。tcl verdict 的 scan 解析在 xsdb 下有环境性
    异常（本地 tclsh 同码通过），v3 改用 regexp 守卫 expr 解析。
  - v3 结果（**决定性**）：POLL0-4 标记正常推进，POLL5 即 DIAG=3——全流程完成：
    `g_mb_id=0x4D423100` 精确、心跳 `hb0=0x1D4A8ACC ≠ hb1=0x1D5FD413` 递增、
    PS_SEQ_W/PL_STATUS 均 0、魔数写已执行（g_soc_start=1）。
    **CPU 侧（A9 master）GP0 mailbox 读通路 LIVE**。历史 H1a wedge 签名在
    "当前 bit（含地址段）+ ≥6 s settle"条件下不复现。
  - 对照组结果（原始无 settle ELF × 当前 bit，两次独立运行）：**wedge 复现，
    且严重度高于历史观测**。首跑：POLL0 mrd 全失败 + 裸 con 撞 "Already
    running"（核不可停）中止；加固版复跑：20 polls × 3 重试共 60 次 stop 全部
    失败、全部 OCM 读失败——调试路径整体死亡。同硬件 minutes 前 delay3 完全
    正常，唯一变量 = 有无 settle ⇒ **无 settle 的首次 GP0 访问触发 PS 级硬
    挂死（疑似 AXI 死锁反压整个 PS fabric，DAP-OCM 通路同死）**。
    推论：(a) 历史 H1a 观测极可能是同一现象的较轻表现；(b) 候选 2（旧 bit）
    不再成立为唯一解释——当前含地址段 bit 同样复现；(c) 生产 FSBL 不触碰
    GP0 孔径，生产流程不受影响；(d) settle 规约为硬性要求而非优化。
    根因深究（ILA 自主捕获可绕过死调试路径）列为可选后续。
  - delay4 结果（**测试设计错误，但收获重要板级证据**）：读探针再次全部成功
    （MB_ID 精确、心跳递增，读 LIVE 复现 2/2），随后 diag 冻结在 2 达 26 s，
    写回读全局量保持初值。复查 RTL 所有权语义后确认：**{0C,10,14} 的"core"指
    SoC 核侧端口，A9 经 GP0 访问属 PS 侧——对 PL_SEQ_R/PL_PAYLOAD 的写入是
    跨侧写，按设计应得 SLVERR**（仿真 S10 早已验证）。板上表现（A9 data
    abort 跑飞或存储悬挂，调试 halt 仍可用）与错误响应一致 ⇒ **板级实锤：
    邮箱访问控制在真实硬件生效**。教训：PS 侧固件绝不可触碰核侧寄存器
    （A9 无异常处理时后果是跑飞）。
  - delay5 结果（**FULL_BOARD_PASS_WRITE，POLL5 即早停**）：
    `g_mb_wr_r=0x00000005`、`g_mb_wr_p=0x00000006`——PS_SEQ_W 两轮写+回读
    精确（可重复性实锤，排除陈旧读）；MB_ID 精确、心跳递增（读 LIVE 复现
    3/3）、魔数写执行、diag=3 全流程完成。**PS 侧合法写通路板级证明成立**。
    tcl 解析器修复（trim 尾随换行）同轮验证有效。
  - **C0-V/C2 证据链闭合汇总**：CPU 读 3/3 LIVE；CPU 合法写 1/1 精确；
    跨侧访问控制板级生效（delay4 SLVERR 签名）；wedge 归因时序类
    （无 settle ×2 硬挂死 vs 有 settle ≥6s 全成功）；PL 链路仿真双配置
    洗清（rev5/6/7 checks=69 errors=0 ×2）；DAP 侧历史 loopback 在案。
    ILA 插桩不再必要（除非日后出现有 settle 仍挂的新证据）。

  **历史 wedge 归因（诚实记录：根因未定，候选如下）**：
  1. 时序因素：历史探针在复位释放/prefill 后立即访问 GP0，无 settle 裕量；
     v3 证明加 settle 后同路径完全正常。
  2. bit 版本因素：原始 c05diag ELF 构建于 12/13 00:04，**早于**含地址段的
     c05_gp0addr800.bit（00:23）——历史 CPU 侧 wedge 轮次可能运行在无
     SEG_gp0_mailbox 的 p4_gp0_maint800.bit 上（PS 硬件对未编址窗口的行为
     未知，可能与工具侧门控不同）。后续 diag3/4/9/11（00:56-01:04 构建）
     所用 bit 无法从现存文件考证。
  3. 方法学伪影：stop/con 轮询循环与 xsdb mrd 尾随换行等工具链怪癖已实锤
     若干（verdict 解析两次踩坑），历史部分观测的可信度需打折。

  **操作规约（采纳）**：
  1. 任何固件在 FPGA_RST 释放/prefill 完成后、首次访问 GP0 邮箱前，保留
     ≥5 s settle 裕量（无 settle 的首次访问已两次实测触发 PS 级硬挂死）。
  2. PS 侧（含 A9/FSBL）只允许写 {00,04,08}、读按协议文档 §3 规则；核侧
     {0C,10,14} 对 PS 侧一律禁触（跨侧写=SLVERR，A9 上表现为 abort 跑飞）。
  3. 生产 FSBL 加入 mailbox 写（READY 广播）前须先通过板级合法写通路验证
     ——delay5 已于 2026-12-13 证明（SEQ_W 两轮写+回读精确）；READY 广播
     本身上线前仍需独立的 FSBL 变体验证周期（含 settle 裕量实测）。
- **安全约束（C2/C3 排序依据）**：wedge 定性完成前，FSBL/固件不得发起对 GP0
  aperture 的访问。READY 广播（FSBL 写邮箱）推迟；门控采用已验证的魔数优先路径
  （FSBL 写 0x600DCAFE 至 DDR 物理 0x100000F0，SoC 侧 0x400000F0 轮询——
  P3-1/A3 验收生产路径）。核侧邮箱自检以独立应用提供（sw/apps/mb_loopback.c，
  编译期开关，不进验收 bit）；**2026-12-13 板级演示 PASS**——mb_loopback_demo.bit
  冷启动 + fsbl_v11 魔数门控，<COM_PORT> 捕获七项全绿（ID 精确、HB 递增 LIVE、
  SEQ_R/PAYLOAD 写读回精确、STATUS busy 置位/清零生效），证据
  evidence/a1_mb_loopback_com5.log。mailbox 双向（PS 侧 + 核侧）板级证据齐备。

  **B1 READY 广播板级验证（2026-12-13，FULL_HANDSHAKE_PASS）**：
  - 实现形态：fsbl_ready 变体系列（lineage main.c + 广播块）+ 核侧应用
    sw/apps/mb_handshake.c（门 #1 魔数轮询 → 门 #2 CMD 轮询 150 s 窗口 +
    每 10 次心跳打印 → ACK busy 窗口写 → 回读校验）。bit：
    mb_handshake_demo.bit MD5 f84e3b4cec0665684f5c34f8f46236b5（构建核验
    READMEM_OK=1 BAD=0、readmem 实锤 mb_handshake.hex、WNS=+1.968/TNS=0）。
  - 迭代链（诚实记录）：v1（settle 后直接写）广播未完成（bc=0）→ v2/v3
    逐块标记定位卡点在 settle 循环内部 → 三 ELF ps7_init 寄存器表字节级
    对比发现**生产时钟调谐代差**：生产 fsbl_v11=lineage 慢配置
    （FDIV@0xF8000108=0x30 / DIV@0xF8000168=0x8 / 0x170=0x400800），老树
    =diag 快配置（0x36/0x9/0x600600，MD5 与 /tmp/c05_diag_delay5 全同）；
    D1 对照（同 bit）：快配置 ELF 全程 ~35 s vs 慢配置 >150 s 仅 2 块 →
    v4 = lineage main + 老树 ps7_init，全流程 ~26 s 内完成。**[2026-12-13 后期更正]** 上述 D1 对比曾归因
    "生产时钟调谐代差"——已被 v5/v6 实测推翻：健康窗口下 LINEAGE（生产）
    配置同样以 golden 速率运行（7.17-7.41M iter/s，与老树配置一致），两代
    ps7_init 实质速度中性（差异仅 3 个时钟寄存器，DDR 参数相同）。D1 慢跑
    的真实原因是间歇性节流 episode（见开放项 (a) 更正版），与配置代差无关。
    v4 选用老树 ps7_init 保留（无害），理由降级为保守选择而非提速必要条件。
  - 终跑三重证据：UART（evidence/b1_ratecurve_com5.log，捕获先于烧写）
    HS:BOOT/MAGIC_OK → HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1
    （魔数后 ~9 s 落地）→ HS:ACK seq_r=00000001 pay=41434b31 status=0 OK →
    HB LIVE → DONE；PS 侧 GP0 force probe {00,04,08}=1/C0DE0100/00010001
    精确落位、核侧 ACK 经 GP0 可见（{10,14}=00000001/41434B31、{0C} busy
    清零）、MB_ID/心跳正常；FSBL 全局量 step=6 chunk=12 bc=1、rb_id/rb0/
    rb1/rb2 全精确 → FULL_HANDSHAKE_PASS_PS_SIDE。**协议 v1 全部语义硬件兑现**。
  - 开放项 (a)——间歇性 ~100× A9 自由运行节流：**[2026-12-13 后期调查结论]**
    机制类别已定案：**A9 时钟二值化门控**（非降频、非带钟总线停顿、非寄存器
    改写）。关键证据链（v5-v11 诊断系列，全部板测）：①周期预算不变——安全段
    5M 迭代块在两次独立运行中烧掉 450.0M PMCCNTR 周期、相差仅 9 周期（逐周期
    确定性执行）；校准自检 delay_loop(100K)=9.00M 周期=90.0 周期/迭代精确。
    ②占空比实测——episode 墙钟 ≥420 s / ≥913 s 内计数周期合计仅 ≤0.69 s
    @667MHz 当量（占空 ≤0.16% / ≤0.08%）：关钟全停（PMCNTR 同步冻结）、开钟
    满速精确标称。③寄存器层面干净——SLCR 0xF8000108/168/170 早晚一致 ×3 跑；
    健康跑中 PLL_STATUS(0xF800010C) 96+12 份采样恒 0x3F 零跳变；SCTLR 静态。
    ④排除清单——hw_server idle 行为（击杀后剩余工作量 12.2 s 内以精确标称
    速率完成）；供电掉电（PL 域 UART/app/心跳全程健康，杀进程不断电）；调试器
    主动 halt（零会话 420 s+ 爬速，且自发恢复与 halt-需-resume 语义不符）；
    ps7_init 配置代差（见迭代链更正）。
    触发者归属（**相关性证据，机制级证明留作开放项**）：严重 episode（分钟级、
    60-100×）只出现在旧 hw_server 实例存活期（晨间至 12:54，发生率 ~6/11 跑）；
    12:59 击杀并重启后新实例 **15 跑全清洁（零严重 episode；若按旧时代
    发生率 p≈0.5 计，随机概率 <0.01%）**，每跑完整握手链验证通过。另记录两例
    宿主侧串口投递停顿伪影（DONE 墙钟异常但块级 dt payload 全标称——检测规约
    见台账），与本现象无关。长寿命实例累积状态（泄漏 target handle / JTAG 链
    状态 / 线程积压等，黑盒不可证）为当前最强候选触发者。
    操作缓解（已验证）：**关键跑前重启 hw_server**；若节流复现，按 v11 协议
    采集 OCM 微块戳取证（96 微块 × PMCCNTR delta + 4 关键 SLCR 寄存器盲采，
    固件 fsbl_ready_v11.elf 在案）。剩余开放：①hw_server 内部机制；②电气层
    （电源纹波/晶振）未完全排除——新实例下若复现 episode 优先查这两项。
    现生产路径不受影响（魔数写在任何长循环之前）；若未来 PS 侧加重计算，
    跑协议须纳入 hw_server 新鲜度规则。
  - 开放项 (b)/工具规约——xsdb 裸 mrd 对 GP0 aperture 被内存映射门拒绝
    （READ_ERR 伪影，曾误判为 fabric backpressure；A9 CPU 侧访问与 -force
    DAP 读均正常）。规约：DAP 读 GP0 孔径一律 mrd -force（halt 前提由
    stop_retry 满足）；取证 tcl 判定措辞已相应修正。
  - 生产上线前置更新：**[2026-12-13 后期更正]** 原表述"settle 预算须按生产
    时钟配置重估（慢配置实测可达分钟级且不稳）"把分钟级不稳归因于慢配置——
    经开放项 (a) 调查证实有误：分钟级停滞均为间歇性节流 episode（外部基础设施
    因素），与配置代差无关。健康基础设施下 A9 速度高度确定（15 跑块级 HB 实测
    全标称、多跑微块周期计数变化 ±0.1%），迭代计数式 settle 预算可按标称速率
    （90 周期/迭代 @667MHz）可靠折算并加裕量；墙钟纪律建议保留（首次 GP0 访问前
    ≥6 s settle 仍为硬规约），跑协议增加 hw_server 新鲜度规则（见开放项 (a)）。
    独立决策项地位不变。

  **B2 生产 FSBL READY 广播板级验收（2026-12-13，PASS_ALL_RUNS）**：
  - 实现形态：生产 FSBL lineage main.c + 锚点断言补丁器 scripts/patch_fsbl_main_ready.py
    （settle 预算=12×delay_loop(5M)≈标称 8.1 s @667MHz，墙钟 ≥6 s 纪律保留）→ 构建配方
    scripts/build_fsbl_ready_v12.sh（提交 756c153）。产物 fsbl_ready_v12.elf MD5
    b08049182d19b83f2262d379f79779f6（workspace verify/ 留档；nm 符号表与取证 tcl 地址核对）。
    载波 bit=_archive/bits/mb_handshake_demo.bit（只读复用，MD5 f84e3b4cec0665684f5c34f8f46236b5）。
  - 验收编排：scripts/b2_board_accept.ps1（镜像入仓库 verify/b2_ready_prod/）——每批
    hw_server 新鲜重启 + <COM_PORT> 捕获先于烧写 + 冷启动烧写 + 每跑三重判定（UART 全链 /
    GP0 -force 活体探针 / OCM 取证 b2_v12_forensics.tcl）。
  - 结果（批次 evidence/b2_ready_prod_20261213_154237/，workspace 侧）：**3/3 跑 ALL=True**
    （BC+FO_PASS+PROBE+UART+WALLCLOCK）；settle 墙钟 Δ=8.994/9.018/8.948 s（全部 ≥6 s）；
    UART 链 HS:BOOT→MAGIC_OK→READY seq=00000001 pay=00010001 VER_OK ddr_ok=1→
    ACK seq_r=00000001 pay=41434b31 status=00000000 OK→HB LIVE→DONE；GP0 活体
    {00}=1/{04}=C0DE0100/{08}=00010001/{0C}=0/{10}=1/{14}=41434B31/{18}=4D423100、
    心跳递增；OCM 全局量 result=0 errs=0 phase=3 soc_start=1 step=6 chunk=0xC
    seq_sent=1 bc=1、rb_id/rb0/rb1/rb2 全精确。判定语：CORE_ACKED / HB LIVE /
    B2_V12_FORENSICS_PASS / PS_SIDE_SEES_BROADCAST_EXACT。**协议 v1 语义在生产
    FSBL 载体上板级兑现**。
  - 诚实记录（三起非 DUT 事件，均已闭合）：①首次尝试（_150656）run1 载波误选
    a3_cache_maint800.bit（早于 P4 mailbox 硬件）致 FSBL 冻结于首次 GP0 访问——代理失误，
    纠正为 mb_handshake_demo.bit；run2 FPGA DONE 引脚未拉高（FPGA_FAIL），随后 PS 侧
    DAP 卡死（DAP status 30000021、APU 不枚举、PL 在位），软件恢复手段穷尽
    （hw_server 重启 ×2、重连循环、显式选目标、jtags 刷新、USB/PnP 排查、PL 重配置
    诊断——PL 通路健康但 APU 仍缺），用户物理断电重启后恢复（事故全记录见同目录
    WEDGE_INCIDENT_NOTE.md）。归属板级状态问题，与 RTL/FSBL 无关。②批次一（_153923）
    硬件侧全绿但 UART 判定 False——根因为编排期望串大小写 bug（`pay=41434B31` vs
    C `%08x` 实际小写 `41434b31`），修复后复跑 3/3 PASS（_154237）；非 DUT 缺陷。
    ③旧取证 tcl `$got(want$want)` 数组引用 bug 随重写版 b2_v12_forensics.tcl 修复。

  **B3 CoreMark + mailbox 共存单一镜像板级验收（2026-12-13，PASS_ALL_RUNS）**：
  - 形态：单一 bit = P4 mailbox RTL + 合并固件——核侧先过魔数门控（60×1s），再等生产
    FSBL v12 的 READY 广播（150×1s，每第 10 次 HS:POLL），VER_OK+ddr_ok 校验后 ACK
    （回显 seq、payload 41434b31="ACK1"）、HB 健康检查 LIVE，随后进入 CoreMark 800 iter
    端到端。PS 侧载具仍为生产 FSBL（fsbl_ready_v12.elf，MD5 b0804918...，见 §6 B2 条目）。
    固件实现：sw/apps/mb_coremark_gate.c（握手链逐字复用 mb_handshake.c）+
    sw/apps/mb_coremark.srcs 清单 + core_main.c 锚点补丁（+8 行，#ifdef MB_COREMARK_GATE，
    基线构建不受影响）。构建：scripts/build_sw.sh mb_coremark -DA3_DDR_DATA
    -DUART_NO_DBG_MIRROR -DITERATIONS=800 -DCOREMARK_PERF_COUNTERS -DMB_COREMARK_GATE
    （text=25616/data=24/bss=2072，bin=25640 B « 64KB）；hex=a3_sw/mb_coremark800.hex
    MD5 9ebc56d98b66b5ea4dc72527d7597b9c（16384 行）；bit=mb_coremark800.bit
    MD5 6603B3f7f54dc1bea56ccfe2bfcdb594（Vivado 批量构建综合日志实锤 READMEM_OK=1
    BAD=0 指向 mb_coremark800.hex，write_bitstream Complete!；4,045,676 B）。
  - 验收编排：scripts/b3_board_accept.ps1（镜像入仓库 verify/b3_coexist/，含 BUILD_NOTES
    构建配方）——hw_server 新鲜重启 + <COM_PORT> 捕获先于烧写 + 冷启动烧写 + A9 resume +
    自适应 OCM 取证（BC_DONE/B2_V12_FORENSICS_PASS）+ 自适应 UART 完成轮询
    （≤18×5 s，HS:NO_MAGIC/HS:NO_READY 早断）；判定含 HS 全链、三路 CRC、
    Iterations/Sec 带 [50,85]、tick/iter 带 [550000,1050000]、settle 墙钟 Δ≥6 s。
  - 结果（批次 evidence/b3_mb_coremark_20261213_161142/，workspace 侧）：**3/3 跑 ALL=True**
    （BC+FO_PASS+PROBE+UART+WALLCLOCK）；settle 墙钟 Δ=9.967/8.974/8.982 s（全部 ≥6 s）；
    ITPS=70.099594/70.099594/70.099595、TPI=713271×3——与 a3_cache_maint800 基线完全一致，
    **门控阶段零可测开销**。RUN1 UART 全链：HS:BOOT→HS:MAGIC_OK→HS:POLL 10 cmd=00000000→
    HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1→HS:ACK seq_r=00000001
    pay=41434b31 status=00000000 OK→HS:HB 1dd77896->20d26929 LIVE→HS:DONE→
    MB:PHASE_COREMARK→A3:PORTABLE_INIT/MAGIC_WAIT/MAGIC_OK/PORTABLE_READY→Total ticks
    570616710→Iterations/Sec 70.099594→crclist 0xe714/crcmatrix 0x1fd7/crcstate 0x8e3a/
    crcfinal 0xcc42→Correct operation validated→CoreMark 1.0 : 70.099594（GCC 15.2.0 -O2
    rv32im_zicsr ilp32 STATIC）→PERF cyc=570616829 inst=230563843 acc=45249540
    wait=90500692 hit=45249459 miss=81。
  - 诚实记录：RUN1 出现一次额外 HS:POLL 10（该跑 READY 到达晚于 10 s，属窗口内正常
    方差，非缺陷）；本批无 DUT 侧异常。

## 7. 变更记录

- 2026-12-13：rv_gp0_mailbox.v 头部注释 DECERR→SLVERR 对齐代码行为（仅注释）。
- 2026-12-13：本文档起草（C2 安全子集）；sweep TB 修复与 rev5/rev6 双配置 PASS 留档
  （build_convsweep/run_rev5_AXI4si_PASS_c44_e0.out、run_rev6_AXI3si_PASS_c44_e0.out）。
- 2026-12-13：rev7 双配置（AXI3-SI / AXI4-SI）checks=69 errors=0 PASS，S12/S13
  跨界突发全绿（run_rev7_A_AXI3si.out / run_rev7_B_AXI4si.out）。
- 2026-12-13：谱系闭环——硬件转换器确证为 gp0_conv_0（AXI3-SI / ID_WIDTH=12 /
  MODE=2），证据链：XPR 引用 + 布线后 DCP 网表检查日志 + 地址段日志；rev7_A
  仿真配置与硬件完全一致。仓库 fpga/bd/design_1.bd 确证为陈旧快照（C3 提交
  准备时标注/清理）。
- 2026-12-13：板级证据链闭合——CPU 侧读 LIVE 3/3（delay3/4/5）、合法写精确
  1/1（delay5：SEQ_W 两轮 5→6）、跨侧访问控制板级生效（delay4 SLVERR 签名）、
  历史 wedge 归因时序类（无 settle ×2 触发 PS 级硬挂死；settle ≥5 s 为硬性
  规约）。C3 验收复用 c05_gp0addr800.bit（READMEM_OK=1 BAD=0、maint800 hex、
  write_bitstream Complete 均在案日志核验）。
- 2026-12-13：A1 核侧板级演示 PASS——mb_loopback_demo.bit（MD5
  e9f75da7cd75368d3b56a9343fb14256；构建核验 READMEM_OK=1 BAD=0、readmem
  实锤 mb_loopback.hex、write_bitstream Complete、WNS=+1.968/TNS=0）。
  a3_cold_boot 冷启动 + fsbl_v11 魔数门控（POLL[0] 即命中），<COM_PORT> 先于烧写
  捕获，七项自检全 OK：MB:BOOT / MAGIC_OK / ID=4d423100 OK / HB LIVE /
  SEQ_R=c0de0001 PAYLOAD=5a5a RW_OK / STATUS busy_seen=1 OK / DONE。
  rv_bram_dp.v 指针已还原 maint800（仓库状态与验收 bit 一致）。

- 2026-12-13：B1 READY 广播板级验证 PASS——fsbl_ready_v4（lineage main +
  老树/diag 代 ps7_init）+ mb_handshake_demo.bit（MD5 f84e3b4cec0665684f5c34f8f46236b5），
  UART/GP0-force-probe/FSBL 全局量三重证据全值精确（§6 B1 条目）；sw/apps/
  mb_handshake.c 入库；fpga/ps7_init_a2new_v11lineage/xil_io.h shim 补入库
  （ps7_init.c 编译依赖的空守卫）；记录生产时钟调谐代差发现、间歇性节流
  开放项与 mrd -force 工具规约。rv_bram_dp.v 指针还原 maint800（无 diff）。
- 2026-12-13（后期）：节流开放项 (a) 调查定案 + 文档更正——机制类别定为 A9
  时钟二值化门控（周期预算不变 450.0M±9 / 占空 ≤0.16% / 寄存器层面干净 /
  四项排除，详见 §6 开放项 (a) 更正版）；触发者归属指向长寿命 hw_server 实例
  累积状态（相关性证据：严重 episode 仅现于旧实例存活期，12:59 击杀重启后 15 跑全清洁）；
  操作缓解=关键跑前重启 hw_server（已验证）。同步更正两处早期误归因：
  ①§6 B1 迭代链"生产时钟调谐代差"（D1 对比实为健康窗口 vs episode 窗口，
  两代 ps7_init 速度中性）；②§6 delay 探针 v2"疑 ps7_init 手工调谐副作用"
  （同源）。诊断系列 v5-v11 资产存 workspace verify/staging（构建/编排/取证/
  分析脚本），板测证据 evidence/b1_v*.log(.ts)，调查台账
  verify/staging/b1_throttle_investigation_ledger.md。rv_bram_dp.v 指针暂指
  mb_handshake_v8.hex（诊断 bit 复用态），收官时还原 maint800。
- 2026-12-13（收官）：诊断资产镜像入库 verify/diag_b1_throttle/（台账/取证 tcl/编排
  ps1/v11 ELF patch+build 脚本/v9 分析 py/v8 app 构建+指针脚本，共 8 件）；核侧诊断
  应用入库 sw/apps/mb_handshake_diag.c（banner 注明差异与来源，仅限诊断不进验收）；
  二进制 ELF/bit/证据日志继续存 workspace。rv_bram_dp.v 指针已还原 maint800（工作树
  全净）。生产 READY 广播推广冻结解除，决策记录与前置清单见台账 §10（workspace 镜像
  verify/diag_b1_throttle/b1_throttle_investigation_ledger.md）。
- 2026-12-13（review 修复批次）：兑现 §2 承诺——移除仓库陈旧 BD 快照
  fpga/bd/design_1.bd（指针与影响面见 fpga/bd/README.md；a2_gen_ps7_init.tcl 头部
  加复用警示）。同批修复（详见当日提交记录）：dc_cacheable 旁路条件收紧至文档
  口径、core_portme PERF hit/miss 改窗口增量、tb_gp0_mailbox/tb_ddr_path 纳入
  regress.sh、生产 FSBL v11 lineage 构建配方入库 scripts/build_fsbl_prod_v11.sh、
  README/docs 索引刷新。cacheable 收紧属 RTL 行为变更：对全部已验收配置静态等价，
  待下次板级跑覆盖确认。
- 2026-12-13（B2）：生产 FSBL READY 广播板级验收 PASS_ALL_RUNS（3/3 跑×三重证据，
  settle 墙钟 Δ=8.948~9.018 s ≥6 s 纪律）；补丁器/构建配方入库（756c153），编排/取证
  文本资产镜像入 verify/b2_ready_prod/，v12 ELF 留档 workspace verify/fsbl_ready_v12.elf；
  两起非 DUT 事件（编排期望串大小写 bug、PS DAP 卡死需断电恢复）诚实记录于 §6 B2 条目。
  台账执行记录见 §10b。
- 2026-12-13（B3）：CoreMark + mailbox 共存单一镜像板级验收 PASS_ALL_RUNS（3/3 跑，
  settle 墙钟 Δ=8.974~9.967 s ≥6 s 纪律；ITPS 70.0996/TPI 713271 与 cache800 基线一致
  →门控阶段零可测开销）。固件 sw/apps/mb_coremark_gate.c + mb_coremark.srcs 清单 +
  core_main.c 锚点补丁（#ifdef MB_COREMARK_GATE）；编排资产镜像入 verify/b3_coexist/
  （ps1+BUILD_NOTES）；载波 bit mb_coremark800.bit（MD5 6603B3F7F54DC1BEA56CCFE2BFCDB594）
  workspace 留档；rv_bram_dp.v 指针更新为 mb_coremark800.hex（新固件 of record）。
  详见 §6 B3 条目。
