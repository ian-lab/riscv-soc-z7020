# B3 共存单一镜像——构建配方与验收说明

里程碑：生产 FSBL READY 广播（B2）之后的推广工作包 B3——把 mailbox 握手门控与
CoreMark 负载合并进单一 PL 固件镜像，在单一 bit 上板端到端验证「PS 侧生产 FSBL
广播 READY → PL 侧门控放行 → ACK → CoreMark 跑分」全链路。板级验收
PASS_ALL_RUNS（3/3 跑，2026-12-13；证据 evidence/b3_mb_coremark_20261213_161142/，
workspace 侧）。

## 固件（PL 侧，WSL 构建）

    bash scripts/build_sw.sh mb_coremark -DA3_DDR_DATA -DUART_NO_DBG_MIRROR \
      -DITERATIONS=800 -DCOREMARK_PERF_COUNTERS -DMB_COREMARK_GATE

- 源文件清单 sw/apps/mb_coremark.srcs = 6 个 coremark .c + sw/apps/mb_coremark_gate.c。
- 门控实现逐字复用 mb_handshake.c 握手链：魔数门控 60×1s / READY 门控 150×1s、
  每第 10 次 HS:POLL、ACK 回显 seq（payload 41434b31="ACK1"）、HB 健康 LIVE/FROZEN；
  失败路径 HS:NO_MAGIC / HS:NO_READY 挂起。成功尾串 HS:DONE + MB:PHASE_COREMARK。
- core_main.c 锚点补丁：#ifdef MB_COREMARK_GATE 在 portable_init 之前调用
  mb_coremark_gate()（+8 行；未定义宏的基线构建完全不受影响）。
- 产物：text=25616/data=24/bss=2072，bin=25640 B（远小于 64KB BRAM）。
- hex 导出 out/mb_coremark.hex → workspace a3_sw/mb_coremark800.hex，
  MD5 9ebc56d98b66b5ea4dc72527d7597b9c（16384 行）；out/mb_coremark.elf
  MD5 e7c7fe59fcc0eed77ef0c41dd174c89a。

## bit 构建（Windows 侧）

- rv_bram_dp.v SYNTHESIS 分支 readmemh 指向 a3_sw/mb_coremark800.hex（指针随本
  里程碑入库；还原用 git checkout -- rtl/soc/rv_bram_dp.v）。
- HEXNAME=mb_coremark800.hex BITNAME=mb_coremark800.bit，Vivado 批量
  （build_scripts/a3_coremark_build.tcl，-nojournal，日志核验 READMEM_OK=1 BAD=0
  且 Synth 8-3876 实锤指向 mb_coremark800.hex、write_bitstream Complete!）。
- 产物 workspace 根目录 mb_coremark800.bit，4,045,676 B，
  MD5 6603B3f7f54dc1bea56ccfe2bfcdb594。

## PS 侧载具

- verify/fsbl_ready_v12.elf（生产 FSBL + READY 广播，MD5
  b08049182d19b83f2262d379f79779f6，workspace verify/ 留档；构建配方见仓库
  scripts/build_fsbl_ready_v12.sh，补丁器 scripts/patch_fsbl_main_ready.py）。

## 验收编排（本目录 b3_board_accept.ps1 的 workspace 依赖）

- scripts/com5_capture.ps1（<COM_PORT> 捕获必须先于烧写）
- verify/a3_cold_boot.tcl（冷启动烧写）
- verify/b2_resume_a9.tcl（A9 resume，B2 复用）
- verify/b2_v12_forensics.tcl（OCM 取证，B2 复用）
- verify/b1_gp0_force_probe.tcl（GP0 -force 活体探针，B1 诊断复用）
- hw_server 新鲜度规则：批次开始前 taskkill + 重启（台账 §10(2)）。

每跑流程：捕获先启 → 冷启动烧写 → A9 resume → 等待 45 s → 自适应 OCM 取证
（BC_DONE=1 且 B2_V12_FORENSICS_PASS，≤4×20 s）→ 自适应 UART 完成轮询
（≤18×5 s 等 "Correct operation validated"，HS:NO_MAGIC/HS:NO_READY 早断）→
.stop → GP0 force probe → 判定。

判定标记：HS:MAGIC_OK / HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1 /
HS:ACK seq_r=00000001 pay=41434b31 status=00000000 OK（注意固件 %08x 小写）/
HS:HB <hex>-><hex> LIVE / HS:DONE / MB:PHASE_COREMARK / 三路 CRC
0xe714/0x1fd7/0x8e3a / Correct operation validated / Iterations/Sec ∈ [50,85] /
tick/iter ∈ [550000,1050000]（Total ticks ÷ Iterations）/ settle 墙钟 Δ ≥ 6.0 s
（HS:READY − HS:MAGIC_OK，.ts dump 口径）。

运行（workspace 侧副本）：

    pwsh -File scripts\b3_board_accept.ps1 -Runs 3 `
      -ExpectBitMd5 6603B3F7F54DC1BEA56CCFE2BFCDB594

本目录为镜像存档；实际执行使用 workspace scripts/ 下副本。

## 结果摘要（2026-12-13）

| 跑 | settle Δ(s) | ITPS | tick/iter | 判定 |
|---|---|---|---|---|
| 1 | 9.967 | 70.099594 | 713271 | ALL=True |
| 2 | 8.974 | 70.099594 | 713271 | ALL=True |
| 3 | 8.982 | 70.099595 | 713271 | ALL=True |

ITPS/tick-per-iter 与 a3_cache_maint800 基线一致 → 门控阶段零可测开销。
诚实记录：RUN1 出现一次额外 HS:POLL 10（该跑 READY 到达晚于 10 s，属窗口内
正常方差，非缺陷）。