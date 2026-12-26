# P9 中断聚合器 rv_irq_agg（PLIC-lite）方案与执行记录

状态：Phase 1（RTL+单元验证+回归+综合冒烟）、Phase 2（软件接口+固件演示+仿真验证+回归登记）、Phase 3（板级验收）均于 2026-12-14 完成；板级 ≥2 跑 PASS_ALL_RUNS。

## §1 背景与现状

- 核只有两根外部中断线：`irq_timer`（CLINT mtimecmp 直连）与 `irq_ext`（原接 UART 单字符接收脉冲，主线固件未使用）。
- 无 PLIC；仅 machine mode；mini-kernel 用 timer tick 做抢占调度；主线应用（CoreMark/CNN/mailbox/DMA/GPIO）全部轮询。
- 痛点：DMA 完成、mailbox PS 写事件、cache 维护完成、GPIO 按键等只能轮询，CPU 无法等待事件。

## §2 目标 / 非目标

目标：

1. 新增 `rv_irq_agg` 聚合器：统一寄存器接口＋多源脉冲锁存＋单电平输出接核 `irq_ext`。
2. 核文件零改动（riscv_core.v / rv_csr.v 不动）；CLINT timer 保持直连（mini-kernel tick 依赖）。
3. 证据链：单元 TB → 全量回归 → 综合冒烟 →（Phase 3）板级验收 ≥2 跑。

非目标（本期不做）：

- 优先级/嵌套/多级中断控制器（不引入 mvien/mideleg 扩展）。
- enable 位之外的逐源阈值屏蔽。
- Phase 2 固件演示与 Phase 3 板级验收另开会话（长任务按阶段拆分）。

## §3 路线选择

| 路线 | 说明 | 结论 |
|---|---|---|
| A 复用 UART RX 线 | 零硬件改动，但源互斥、语义纠缠 | 否 |
| B 聚合器（选定） | 新增 rv_irq_agg，N_SRC=8 留扩展；地址页 0xF020_0000 占 demux index 7（.N 7→8）；聚合单线替换 uart_irq 接 irq_ext | **是** |
| C 核 CSR 扩展 | custom platform bits 16-31，专用线最多 +16，但须改 riscv_core.v/rv_csr.v——集成级风险（P5 教训 ca0aa38：core/集成缺陷只在综合暴露） | 否 |

## §4 寄存器映射（0xF020_0000 页，字对齐，rd_idx=awaddr/araddr[3:2]）

| 偏移 | 名称 | 访问 | 说明 |
|---|---|---|---|
| 0x00 | PENDING | R/W1C | 事件粘滞位；单拍脉冲置位；写 1 且字节选通命中才清（wstrb[k/8] & wdata[k] 参与判定），写 0 不清；同拍置位+清除时置位胜出（事件不丢） |
| 0x04 | ENABLE | R/W | 整字覆写（软件约定恒整字写）；`irq_out = \|(pending_q & enable_q)` 电平 |
| 0x08 | ID | R | 32'h4941_4731（"IAG1"） |
| 0x0C | 保留 | R0/W 忽略 | — |

源 bit 分配（N_SRC=8，bits[7:5] 在 SoC 侧接 0）：

| bit | 源 | 脉冲产生点（本次接入方式） |
|---|---|---|
| 0 | UART_RX | rv_uart `.irq`（uart_irq 原语义，经 assign 转接） |
| 1 | DMA | rv_dma 新输出 `irq_pulse` = (e_st==E_FIN) \| go_pulse&&(running\|\|!val_ok)（done 与 err 都报，err_code 见 DMA STATUS） |
| 2 | MAILBOX | rv_gp0_mailbox 新输出 `evt_pulse` = g_wr_fire&&g_wr_ok&&awaddr[7:0]==O_PS_SEQ_W（协议 v1 READY 广播 rides on 此写） |
| 3 | CACHE_MAINT | riscv_soc 内 dc_maint_status[1] 上升沿检测（覆盖 op==0 立即完成/SCAN/WB 三个 done 置位点） |
| 4 | GPIO_EDGE | rv_gpio 新输出 `irq_edge` = key 两级同步后任意跳变（异或采样）；读路径不变 |

## §5 集成要点（riscv_soc.v）

- `sel_of` 扩为 8 位；`a[31:16]==16'hF020` → index 7；demux `.N(8)`。
- aw/w/b/ar/r 各增一对 agg_* 握手线；8 处 concat assign 全部 MSB=index 7 前置。
- u_irq_agg 实例置于 CLINT 之后；`.evt(irq_evt_bus)`、`.irq_out(agg_irq)`；核 `.irq_ext(agg_irq)`（原 uart_irq 不再直连核）。
- 外设模块只增输出端口（rv_dma.irq_pulse / rv_gpio.irq_edge / rv_gp0_mailbox.evt_pulse），内部逻辑追加式，读写路径零改动。
- misc_slv / cache FSM / DMA 寄存器拦截层不触碰。

## §6 软件接口（Phase 2 已实施，2026-12-14）

- sw/lib/soc.h：IRQ_AGG_BASE 0xF0200000UL＋PENDING/ENABLE/ID 宏＋逐 bit 掩码。
- sw/lib/trap.c：cause==0x8000_000B（machine external）分支：低→高扫 pending&enable → 调注册 hook（irq_hook_set API）→ W1C 该位；无 hook 时屏蔽防风暴。异常路径不变（soc_exit(0xE0+cause)）；timer 路径（0x8000_0003）不变。
- sw/apps/irq_demo.c：T1 UART echo 中断 / T2 DMA 完成中断 vs 轮询对比 / T3 DMA err_code=1 中断 / T4 cache flush 完成中断（status=0x2）/ T5 GPIO 按键计数中断。

### 6.1 落地形态（与规划的差异增补）

- trap.c 分发语义细化：快照 `pending & enable` 后按位序扫描（处理期间新到事件不丢——电平 irq_out 引发下一轮 trap）；无注册 hook 的源整字回写屏蔽该位（防风暴），分发路径不打 printf（保持代码紧凑，s 寄存器审计见 §8.7）。
- `irq_hook_set(bit, fn)`：8 槽函数指针表（bss 零初启），demo 按需逐测试注册。
- irq_demo 环境自适应设计：T2 兼作 DDR 可用性探针（无 DDR 环境 GO 立即 err_code=5 → 此后 T2/T3b 走 SKIP 语义，且绝不触碰 0x4xxx_xxxx 窗口——该窗口仿真译码到 misc DECERR，cache FSM 若对"脏行"回写会挂在 tb_soc 绑死的 DDR 端口上）；T3 拆 T3a（dir=3→code6，两环境一致）＋T3b（未对齐 SRC→板级 code1／仿真 code5，由 v_code 优先级 DIR>DDR_EN>对齐>区域>魔数页决定）；T4 板级先造脏行再 FLUSH|INVALIDATE、仿真空 cache 裸触发；T5 仿真短窗（2ms）SKIP_NO_KEY 快进，`-DIREQ_DEMO_REQUIRE_KEY` 严格模式把超时转 FAIL。
- SIM_FAIL_ID 编码：1=IAG_ID 2=T1 3=T2a 4=T2b 5=T3a 6=T3b 7=T4 8=T5（严格模式）9=LAYOUT；通过出口＝main return 0 → crt0 soc_exit(0)。
- 事件旗标纪律（踩坑实录见 §8.7）：旗标清零与 hook 注册必须先于任何 enable 写入。

## §7 验证矩阵

| 阶段 | 内容 | 结果 |
|---|---|---|
| S1 | tb_irq_agg 单元 TB T1-T7（复位态/ID、脉冲+W1C 字节 lanes、enable 门控电平语义、五源同拍、背靠背脉冲不丢、保留偏移、宽度截断）＋axi_lite_checker 协议检查 | **PASS** 2026-12-14（cycles=286；写 21/读 26 全过检） |
| S2 | scripts/regress.sh 全量 8 项（core/test_basic/test_axierr/test_periph/hello/mb/ddrpath/irqagg） | **PASS 8/8 ×2 轮**（连线修复前后各一轮），irqagg 已登记入 regress.sh |
| S3 | XPR sources_1 加 rv_irq_agg.v（verify SRC_COUNT=1，SOURCES_TOTAL=145）＋synth 冒烟（OOC+顶层） | **PASS**：两轮均 OOC/TOP `synth_design Complete!`、TOP_ERR=0；第 1 轮暴露 2 处真实连线缺陷（见 §8），修复后第 2 轮 evt 警告清零 |
| S4 | 板级：irq_demo 载波 ≥2 跑 PASS_ALL_RUNS；<COM_PORT> 先开、冷启动、hw_server 新鲜度 | **PASS_ALL_RUNS** 2026-12-14（2/2；T1/T2/T3/T4 PASS，T5 两轮 SKIP nokey，详 §8.8） |
| S5 | Phase 2 固件仿真：tb_soc 跑 irq_demo（make soc APP=irq_demo）＋全量回归 9 项 | **PASS** 2026-12-14（irq_demo cycles=942249、UART 194 字节：T1 FIRED c=4b／T2 SKIP noddr e=5／T3a c=6／T3b c=5 sim／T4 st=2 bare／T5 SKIP；回归 9/9 含 hello 零回归） |

## §8 执行记录（2026-12-14）

### 8.1 补丁落地

- 锚点式原子补丁 5 个既有文件：rtl/bus/rv_dma.v（+busy/irq_pulse 输出）、rtl/bus/rv_gp0_mailbox.v（+evt_pulse 输出）、rtl/periph/rv_gpio.v（+irq_edge 输出与同步链）、rtl/soc/riscv_soc.v（译码 8 路/agg_* 握手/u_irq_agg 实例/事件总线/核 irq_ext 改接）、sim/Makefile（PERIPH_SRCS+simv_irqagg/irqagg 目标）。
- 新增 2 文件：rtl/periph/rv_irq_agg.v、tb/bus/tb_irq_agg.v。
- 补丁脚本三轮迭代（锚点计数失配两次即全量回滚，零磁盘副作用后才落盘）；提交前清理插入块尾随空白（rv_gpio.v 3 处）并对齐 Makefile 续行 tab。

### 8.2 S1 期间修复的三个问题（均为新代码自身缺陷，非回归）

1. tb_irq_agg.v：axi_read 误用函数式返回赋值（task 内 `axi_read = val;` 非法）→ 改 output 形参，26 处调用点同步改写。
2. rv_irq_agg.v：rd_mux 声明 wire 却在 always 块赋值 → 按 rv_clint.v 惯例改 reg。
3. sim/Makefile：simv_irqagg 漏编 tb/bus/axi_lite_checker.v（URMI）→ 补齐（与 mb/soc 目标一致）。

### 8.3 S3 综合冒烟捕获的真实集成缺陷（重要教训）

- 第 1 轮冒烟 TOP_ERR=0，但 OOC 日志有 2 条新警告：`Net evt_uart_rx / evt_cache_maint in riscv_soc does not have driver`（Synth 8-3848）——初版补丁漏了两条 assign（uart_irq→evt_uart_rx、cache_maint_done_pulse→evt_cache_maint）。
- 为什么 VCS 没拦住：单元 TB 直接向聚合器灌 evt；soc 回归固件尚未走聚合器路径；仿真中悬空线=Z 被 `if(evt[k])` 静默当假。**只有综合会喊"no driver"**——P5 教训（ca0aa38）的又一变体。
- 修复后第 2 轮：evt 警告清零（nodriver_total 6→4，tying_total 恒 100），u_irq_agg 层级在案；cell 数 50→55 的差异同根因自洽（第 1 轮两事件线被绑 0 后常量折叠吞掉部分逻辑）。

### 8.4 rdata 类警告定性：csr_slv 惯用法噪声，非缺陷

- 签名：`Net rdata ... does not have driver`（rv_uart/rv_gpio/rv_clint/rv_irq_agg 四模块全有）＋ `tying undriven pin u_csr:rdata[..]`（clint/gpio/uart 各 32、irq_agg 4）。
- 根因：rv_axi_lite_csr_slv 对 input 端口做持续赋值 `assign rdata = rd_data;` 向外驱动父级网络；Vivado 2018.3 在中间 elaboration pass 发警告，最终网表功能正确。
- 板级反证：sw/lib/uart.c 的 `while (!(UART_STAT & UART_ST_TX_BUSY/RX_AVAIL))` 是阻塞式 AXI 读轮询；P7/P8 板级验收（PASS_ALL_RUNS）完全依赖 RX_AVAIL 读路径收浏览器帧——若综合后 rdata 真绑 0，P7/P8 必挂死。故定性为噪声，不改动共享骨架（动它反而引入四模块回归风险）。

### 8.5 环境事故（非设计问题，诚实记录）

- WSL 重启后本地 FlexLM 许可证服务（lmgrd/snpslmd，<LICENSE_SERVER>，<LICENSE_FILE>）未自启 → VCS "Cannot connect to the license server"。手动 setsid nohup 拉起后恢复；工作区 .workbuddy/p9_staging/run_tb2.sh 内置自动恢复逻辑可复用。长期方案（systemd 用户会话当时启动失败）待定。

### 8.6 资产位置

- 仓库：rtl/periph/rv_irq_agg.v、tb/bus/tb_irq_agg.v、docs/P9_IRQ_PLAN.md（本文档）、sim/Makefile、scripts/regress.sh 及 §8.1 所列修改。
- 工作区（不入库）：build_scripts/p9_verify_sources.tcl、p9_synth_smoke.tcl（+两轮 vivado 日志）、_archive/legacy_dirs/a2_rebuild/a2_bd.xpr（sources_1 +rv_irq_agg.v）、.workbuddy/p9_staging/（补丁/驱动脚本留档）。

### 8.7 Phase 2 软件接口与固件演示（2026-12-14）

- 落地规模：sw/lib/soc.h +16 行（聚合器宏节）、sw/lib/trap.c +23 行（hook 表＋注册函数＋code==11 分支）、sw/apps/irq_demo.c 新增 331 行、scripts/regress.sh +1 行（irq_demo 登记）。锚点式原子补丁（tempfile+os.replace、锚点计数断言、全有或全无），字节级保真无 CRLF 混入。
- 仿真证据（tb_soc，DDR_EN=0 纯 BRAM 环境）：SOC RESULT: PASS cycles=942249（~18.8ms，低于默认 40ms 超时，无需 SIMARGS）；UART 输出 194 字节——T1 echo 'K'（c=4b n=1）、T2 SKIP noddr e=5（探针路径本身即走完 DMA 错误中断全链路）、T3a F c=6、T3b F c=5 sim、T4 F st=2 bare、T5 SKIP nokey、SUM＋PASS_ALL。
- 全量回归 9/9 PASS 一轮（core/test_basic/test_axierr/test_periph/hello/mb/ddrpath/irqagg/irq_demo）：hello PASS 证明 trap.c 改动对既有 C 应用零回归（timer 路径未动）；irqagg 单元 286 cycles 同 Phase 1。
- **首版 TIMEOUT 踩坑（诚实记录）**：首轮 SOC RESULT: TIMEOUT（mepc=0xcac、rx_valid=0、mie=0x800、mtimecmp 全 1）。反汇编定位 mepc 恰落在 T1 配置段 ENABLE=bit0 写之后。根因＝竞态：TB 于 100µs（banner 打印期间）发刺激 'K'，rx_valid 粘滞置位；聚合器 pending 无条件锁存 evt（与 enable 无关），UART_CTRL=1 写入当拍 uart_irq 即高、bit0 立即挂起；ENABLE 写入后 trap 即至，hook 消费 'K' 并 cnt++——但 main 其后的 `f_uart_cnt = 0`（源码顺序放在 enable 写之后）把已发生的事件清掉；TB 只发一个字符 → T1 等待窗（2000ms）空转至仿真超时。修复＝旗标清零与 hook 注册前移至所有 enable 写入之前（T1/T2/T3 统一纪律）。教训固化入 irq_demo 头注释与 §6.1：**事件旗标初始化必须先于任何使能写入**。RTL 全程零缺陷（T1 的 trap/hook/W1C/mret 链路在首轮实际已正确工作）。
- 陷阱路径 s 寄存器审计：weak trap_entry（crt0.S）只用 sp/t0/a0/a1；trap_handler_c 编译产物用 s0-s8 但序言保存/尾声恢复平衡（ABI 合规），分发循环与 ENABLE 屏蔽 RMW 均正确；hook 全部最小实现无 printf。结论：**共享启动代码零改动**（kernel strong trap_entry 先例未启用）。
- GO 位澄清（考证记录）：dma_demo 的 `DMA_GO_BIT 4u` 是值 4 即 bit2，与 rv_dma `go_pulse=...reg_wdata[2]`、tb_dma dma_go `{28'd0,2'b01,dir}` 三方一致——勘察初期曾误读为 bit 索引，对照 tb_dma 后确认无缺陷。irq_demo 相应改用 `(1u << 2)` 写法防再误读。
- 环境注记：本阶段 WSL 许可证服务（<LICENSE_SERVER>）在案在线，驱动脚本内置 setsid nohup 恢复逻辑备用；simv 重编译＋9 项回归总耗时 ~44s。

### 8.8 Phase 3 板级验收（2026-12-14）

- 板级安全门控：发现 Phase 2 irq_demo 原版没有 FSBL DDR 魔数门控；T2 DMA 访问 0x4xxx_xxxx 若早于 PS DDR 校准会挂死整核。增加 IRQ_DEMO_BOARD_GATE 编译期变体：在业务测试前轮询 SoC 地址 0x400000F0，等待魔数 0x600DCAFE，60×1s 窗口超时则打印 IRQ_DEMO:FAIL GATE id=10 并退出；默认仿真版本不定义此宏，避免 tb_soc DDR_EN=0 下永远等魔数。两个变体均构建，默认版本 tb_soc 仍 PASS cycles=942249。
- 载波资产：工作区 p9_irq.bit MD5 9D2BC8145DAFF4FAB62C27E4510BF115（4,045,676 B）；a3_sw/irq_demo_brd.hex MD5 120689235F4AC63C46CD01C054030990；WSL out/irq_demo_brd.hex 与工作区导出哈希一致。rtl/soc/rv_bram_dp.v SYNTHESIS $readmemh 指针现指向该板级 hex。Vivado 干净重建日志 build_scripts/p9_irq_clean_build.log：FASHION_MODEL_CLEARED 为空、综合命令无 FASHION_MODEL、READMEM_OK=1 BAD=0、IMPL_STATUS: write_bitstream Complete!；bit 生成成功。首次构建暴露 XPR 持久化 P8 FASHION_MODEL=1，故在本地批处理 Tcl 默认路径增加清理 fileset 宏及综合 run MORE OPTIONS 后重建；仓库设计源不受其影响。
- 板级证据目录：verify/p9_irq/evidence/20261214_225127/，包含两轮 <COM_PORT> 原始 UART（含行时间戳）、coldboot XSDB 输出及逐轮摘要。Run1/Run2 均打印 IRQ_DEMO:MAGIC_OK、T1 F c=4b n=1、T2a F cyc=389 b=256、T2b P cyc=389 ok、T3a F c=6、T3b F c=1 brd、T4 F st=2、T5 SKIP nokey、IRQ_DEMO:PASS_ALL；两轮 summary 均 PASS=True。
- T5 口径诚实说明：两轮没有人为按物理按键，T5 明确记为 SKIP nokey，不是 GPIO FIRED 证据；板级验收脚本将其视为非阻塞环境自适应项。若后续需要证明按键源，应运行严格模式固件 -DIREQ_DEMO_REQUIRE_KEY 并在提示窗口实际按键。
- 验收编排：仓库 scripts/p9_board_accept.ps1（重启 hw_server → <COM_PORT> 捕获先行 → xsdb verify/a3_cold_boot.tcl → 等 MAGIC_OK 后由唯一 <COM_PORT> 所有者发送 K → 检查全部标记；2/2 P9_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS）。scripts/com5_capture.ps1 增加可选刺激参数；默认空值，既有捕获用法不变。
- 编排事故诚实记录：首版在冷启动前发 K，复位时字节丢失导致两轮 FAIL T1_UART；另一版独立打开 <COM_PORT> 发送被捕获进程独占拒绝。修复为同一捕获进程监测 MAGIC_OK 后发字节；修复后两轮通过。全量回归 9/9 RC=0（含 irq_demo 942249 cycles）。
- 资产归档：verify/p9_irq/evidence/20261214_225127/ 为已入库板级证据；工作区根 p9_irq.bit 与 a3_sw/irq_demo_brd.hex 不复制进仓库，保持大体积构建产物工作区策略。

## §9 后续阶段

- ~~Phase 2~~ 已完成（2026-12-14）：§6 软件接口落地＋irq_demo T1-T5＋仿真验证（§7 S5）＋回归登记；rv_bram_dp.v HEXNAME 指针对齐移交 Phase 3 载波构建（Phase 2 完成时为 cnn_uart_recog.hex；Phase 3 后为 irq_demo_brd.hex）。
- ~~Phase 3~~ 已完成（2026-12-14）：安全门控板级变体、干净载波 bit 构建、2/2 板级 PASS_ALL_RUNS、证据归档及 README/AGENTS 同步（§8.8）。
- 可选增强（未排期）：N_SRC 扩至 31 上限内的新源接入；SoC 级 tb_soc 增加聚合器读回/脉冲注入探针（防 §8.3 类缺陷的仿真侧补位）。

## 整理后的历史工具位置（2026-12-14）

§8.5/8.6 中的工作区 `.workbuddy/p9_staging/` 已整体可逆归档到
`_archive/cleanup_20261214_p9/p9_staging/`，包括 run_tb2.sh 与失败过程记录。
这些是历史复现工具，不是当前构建/验收依赖；现役入口仍为 scripts/p9_board_accept.ps1。
