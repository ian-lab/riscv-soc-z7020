# P5 DMA 引擎——构建配方与板级验收说明（S3）

里程碑：P5 DMA v1 RTL 单元验证 PASS（提交 c62ecbf）之后的 S3 固件＋构建＋板级验收。
板级验收 **PASS_ALL_RUNS**（2/2 跑，2026-12-13；原始证据 workspace 侧
evidence/p5_dma_20261213_183149/，含 UART 全文/时间戳 dump/coldboot/summary）。

## 固件（PL 侧，WSL 构建）

    bash scripts/build_sw.sh dma_demo -DUART_NO_DBG_MIRROR

- 单 TU sw/apps/dma_demo.c（无 .srcs）；text=13684/data=0/bss=8（镜像尾 ~0x3580，低于
  BRAM_BUF_A=0x6000 布局守护线；运行时自检 DMA:LAYOUT 打印 _end 实值）。
- 序列：魔数门控（60×1s 窗口，P3-1/B3 同款纪律）→ 错误寄存器自检（未对齐 LEN 应
  err=1/code=1 且不置 done）→ 三方向 DMA 轮次循环（墙钟 >=10s；每轮完整一致性纪律：
  填源→flush→DMA→invalidate→CRC 读回校验）→ CPU memcpy 基线（与 T3 同区同长，
  mcycle 计时，NBASE=256）→ 吞吐/加速比表 → DMA:PASS_ALL 后挂起。
- 缓冲布局（避开魔数页 0x4000_0xxx / A2 结果寄存器）：DDR_SRC=0x40004000(T1 源)、
  BRAM_BUF_A=0x6000(T1 目的)、BRAM_BUF_B=0xA000(T2 源)、[0xE000,0x10000) 栈余量、
  DDR_DST1=0x40018000(T2 目的)、DDR_SRC2=0x4002C000(T3 源=基线源)、
  DDR_DST2=0x40040000(T3 目的=基线目的)；各缓冲独立盐值（0/0x10000/0x20000），
  跨区污染会被 CRC 捕获。
- 编程纪律同 tb_dma.v dma_prog：先 SRC/DST/LEN，DIR 与 GO 分拍（go_pulse 当拍用
  dir_q 寄存值，同拍写会按旧方向校验）。单笔看门狗 2s 墙钟（v1 RTL 无内置 watchdog，
  上层轮询超时暴露挂死并大声 DMA:FAIL，绝不静默通过）。
- 产物：out/dma_demo.hex MD5 0761ab6b193d56930282df1047f215b9（16384 行）；
  out/dma_demo.elf MD5 0fc5b7f42d6fba1ac817ef21240d7095；workspace a3_sw/p5_dma_demo.hex
  镜像一致。
- 已知 cosmetic：DMA:ROUNDS 打印的是末轮 0-based 索引（实际轮数=打印值+1；字节口径
  802816=49×16384 佐证）。S4 顺手修或保留皆可。

## bit 构建（Windows 侧）

前置改动两项：

1. rtl/soc/riscv_soc.v u_ddr_arb 实例末端口 .sh_rready 尾逗号去除——Vivado Synth 8-2543
   （port connections cannot be mixed ordered and named）根因。教训：VCS 单元 TB 只编译
   子模块子集，riscv_soc.v 全文件语法首次被 Vivado 综合检验，此类缺陷会在综合才暴露。
2. a2_bd.xpr sources_1 fileset 加入三个 P5 文件（rv_ddr_arb.v / rv_dma.v /
   rv_bram_port_mux.v，//wsl.localhost UNC 原地引用 + UsedIn synthesis/implementation/
   simulation 属性）。做法：直接 XML 编辑（备份 .workbuddy/p5_staging/a2_bd.xpr.bak_before_p5）
   + build_scripts/p5_verify_sources.tcl 重开验证（P5_SRC_COUNT=3）。mref 的 RTL 收集在
   launch 时动态解析纳入 OOC read_verilog（rv_gp0_mailbox.v 先例实证，12-11 快照担忧不成立）。

- rv_bram_dp.v SYNTHESIS 分支 readmemh -> a3_sw/p5_dma_demo.hex
  （patches/p5_ptr_patch.py 幂等锚点补丁，工作区工具不入库）。
- HEXNAME=p5_dma_demo.hex BITNAME=p5_dma.bit，Vivado 批量
  （build_scripts/a3_coremark_build.tcl，-nojournal，日志 build_scripts/p5_dma_build.log）。
- 硬校验全过：READMEM_OK=1 BAD=0（Synth 8-3876 实锤读入 p5_dma_demo.hex）、OOC 日志
  rv_ddr_arb/rv_dma/rv_bram_port_mux 三模块 done synthesizing、write_bitstream Complete!。
- 时序：route 后 Estimated WNS=+1.169ns / TNS=0.000（上一版 mb_coremark800 为 +1.591ns，
  DMA 新逻辑消耗 ~0.42ns 裕量，50MHz 仍达标）。
- 产物 workspace 根目录 p5_dma.bit，4,045,676 B，MD5 240B62D42A80D90DA734AC8DF4DD6E16。

## PS 侧载具

- a2_win_files/fsbl_v11.elf（MD5 035030E357DB49E3B2BE4CDC8E79383E）：DDR 校准 +
  ps7_post_config + 魔数写入。demo 仅门控魔数，不依赖 READY 广播；a3_cold_boot.tcl
  见魔数后 A9 留 HALTED 对 v11（无尾处理）无害——A3/cache 时代同款已证模式。

## 验收编排（本目录 p5_board_accept.ps1 的 workspace 依赖）

- scripts/com5_capture.ps1（捕获必须先于烧写）、verify/a3_cold_boot.tcl（冷启动烧写）
- hw_server 新鲜度规则：批次开始前 taskkill + 重启（台账 §10(2)）
- 每跑流程：捕获先启 → 冷启动烧写 → settle 20s → 自适应 UART 完成轮询（<=14×5s 等
  DMA:PASS_ALL，DMA:NO_MAGIC/DMA:FAIL 早断）→ .stop → 判定。
- 判定标记：全链 DMA:MAGIC_OK / DMA:ERRCHK ok / DMA:T1..T3 ... PASS / DMA:PROG >=1 行 /
  DMA:ROUNDS / DMA:T{1,2,3}_MBS / DMA:CPU_BASE / DMA:SPEEDUP / DMA:PASS_ALL +
  墙钟 delta(MAGIC_OK->PASS_ALL) >= 10s（RUN_MIN_S 纪律）。
- 吞吐不设硬门槛（功能判定以 CRC 为准），数字进 summary.txt 供人工审阅。

## 实测结果（2026-12-13，2/2 跑 PASS_ALL_RUNS）

| 方向 | Run1 MB/s | Run2 MB/s | 引擎周期合计 | 备注 |
|---|---|---|---|---|
| T1 DDR->BRAM 16KB | 16.71 | 16.74 | ~2.40M | 读延迟受限（RD_CAP=4 流水线） |
| T2 BRAM->DDR 16KB | 33.32 | 33.32 | ~1.20M | 关键路径无 DDR 读延迟，最快 |
| T3 DDR->DDR 16KB | 16.60 | 16.62 | ~2.42M | 与 T1 同量级 |
| CPU memcpy 基线 | 2.82 | 2.82 | 74.3M/256 拷贝 | volatile 字循环，含缓存缺失 |

- 加速比（T3 vs CPU）：5.88x / 5.89x；每跑 49 轮（DMA 阶段墙钟 11s）；
  ERRCHK status=0x14（err|code1）真硬件生效；三轮 CRC edda7848/2e6395b7/13b5f79c
  互异（盐值隔离生效）；时间戳 dump：MAGIC_OK@+11.792s -> PASS_ALL@+23.421s。
- 计划 §2 预期（DMA 10-30 MB/s、CPU 3-4 MB/s）实证命中；真 INCR burst（v2）空间见计划 §7。

## 经验沉淀

1. VCS 单元 TB 不编译 riscv_soc.v 全文件——SoC 集成改动的语法首检在 Vivado 综合；
   实例端口尾逗号这类缺陷应在提交前用本地 elaboration 检查或仔细 review 拦截。
2. XPR sources_1 直接 XML 编辑 + 重开验证 tcl 是加文件入工程的可靠路线。
3. PS 5.1 脚本纯 ASCII 纪律不变；复杂内容经 PowerShell here-string 落盘避免引号绞碎。

## S4 零回归复跑（2026-12-13）

- 配置：rv_bram_dp.v 指针还原 a3_coremark_maint800.hex，按本配方 tcl/XPR 重建（含 P5 三模块，
  OOC 日志实证 rv_ddr_arb/rv_dma/rv_bram_port_mux 均综合）。
- 产物：workspace p5_regress_maint800.bit（md5 2F16AE3CE3D8589C880123CB4F7AD9A7，4,045,676 B；
  READMEM_OK=1 BAD=0；route 后 WNS=+1.169/TNS=0，与 P5 主构建一致——同 netlist 仅 BRAM 镜像不同）。
- 板级：auto_accept -ExpectIterations 800 一次过 PASS——70.098778 iter/s／tick/iter 713,279.2／
  vs_A2 1.1241×，CACHE_MAINT status=0x00000002，三路 CRC 0xe714/0x1fd7/0x8e3a，validated，11.41s。
  结论：P5 RTL 下零功能/性能回归（基线 70.098765/713,279，相对偏差 <2e-5）。
- 证据：workspace evidence/auto_accept/p5_regress_maint800_20261213-191247/。
- 附注：Codex/exec 会话中经 cmd /c 启动的 powershell.exe 5.1 模块自动加载失效（Get-FileHash 等
  不可识别），auto_accept 应直调 powershell.exe -NoProfile -ExecutionPolicy Bypass -File
  scripts\auto_accept.ps1。
