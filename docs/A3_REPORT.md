# A3 DDR 数据区验证与优化报告

日期：2026-12-12　平台：MicroZus-20（XC7Z020），RV32IM SoC @50 MHz，PS `S_AXI_HP0`

## 1. 结论

- **A3（仅 `static_memblk` 放 DDR，代码/栈留 BRAM）验收 PASS**：31.314077 iter/s，
  相对 A2 基线 62.360915 iter/s **慢 1.9915×**。
- 根因：每次 DDR 数据访问平均多 **14.06 周期**的 HP0 往返延迟（不是带宽）。
- 加 **2 KB 直接映射 D-cache** 后：**70.099594 iter/s**，反超 A2 **1.1241×**，
  命中率 99.999%，CPI 5.541 → 2.475。

## 2. 最终数据

| 配置 | iter/s | tick/iter | CPI | DDR 等待占比 | CoreMark/MHz |
|---|---|---|---|---|---|
| A2：数据在 BRAM | 62.360915 | 801,784 | 2.782 | 0 | 1.247 |
| A3：数据在 DDR，无 cache | 31.314077 | 1,596,726 | 5.541 | 63.96% | 0.626 |
| A3 + 2 KB D-cache | **70.099594** | **713,271** | **2.475** | 15.86% | **1.402** |

三组运行三路官方 CRC 均为 `0xe714 / 0x1fd7 / 0x8e3a`，均打印
`Correct operation validated`，运行时长均 ≥10 s。

> `crcfinal` 随迭代次数变化（1 次→`0xe714`、700 次→`0x65c5`、800 次→`0xcc42`），
> 不是硬判据；三路 CRC 与 CoreMark 自带的校验才是。

## 3. 实验定义

- 代码/栈/`.rodata` 在 64 KB BRAM；仅 `static_memblk`（2000 B）经
  `.ddr_data (NOLOAD) @ 0x40002000` 落到 PL DDR 窗口。
- SoC 窗口 `0x4000_xxxx` → PS 物理 `0x1000_xxxx`（偏移 `0x3000_0000`）。
- FSBL 完成 DDR 校准 + `ps7_post_config()`，写就绪魔数 `0x600DCAFE` 到
  `0x100000F0`；PL 固件经 `0x400000F0` 轮询后开跑。
- CoreMark 700 次迭代（cache 版 800 次，满足 ≥10 s 规则）。

## 4. 关键根因与修复（按发现顺序）

1. **BRAM 初始化镜像被写死成 `ddr_path_test.hex`**
   `rtl/soc/rv_bram_dp.v` 在 `` `ifdef SYNTHESIS `` 下硬编码旧路径，Tcl 注释与实际不符，
   导致 13:19 的 "A3" bit 里根本不是 CoreMark。
   修复：指向构建指定的 hex，并由构建脚本硬校验综合日志
   （`READMEM_POINTS_A3_HEX=1`、`READMEM_OK=1 BAD=0`，否则直接失败）。

2. **profiling 窗口与板级软复位同地址**
   `start_time()` 写 `0xF000_0008`，该地址 bit0=1 触发 `soc_rst_req`，SoC 每次进
   `iterate()` 就复位（实测 30 次/秒的启动循环）。
   修复：`0xF000_0008` 只保留软复位，新增 `0xF000_002C` 作为 profiling 窗口。

3. **反复 PL 重配置后 HP0 读通道挂死**
   PL 读 DDR 恒 0、PS 侧正常；单次 probe 正常，多次 `fpga -f` 后出现。
   处理：烧写前先 `rst -system` 再配置（`verify/a3_cold_boot.tcl`）。

4. **D-cache 首版 ack/req 竞态**
   主桥 `ack` 比回到 IDLE 早一拍；cache 在 ack 当拍仍保持 `x_req=1`，主桥把同一请求
   再发一次 → UART 字符翻倍（`RRIISSCC--VV`）、`WB→FILL` 用错地址。
   修复：`x_req = x_req && !x_ack`。

## 5. 性能分析（P1）

### 5.1 HP0 延迟微基准（CLINT 计时，N=2000，含 12 周期循环开销）

| 项目 | 周期/次 |
|---|---|
| BRAM 读 | 21 |
| DDR 读（扫描 / 同址 / 依赖链） | 35 / 32 / 28 |
| DDR 写 | 26 |
| DDR 读改写 | 44 |
| DDR 字节读 / 半字读 | 35 / 37 |
| DDR 字节写 | 25 |

HP0 单次读约 23–28 周期、写约 14–26 周期；字节/半字无额外惩罚。

### 5.2 性能计数器（`0xF000_0030..0x0050`，只读）

mcycle / minstret / DDR 访问数 / DDR 等待周期 / 分支数 / DDR 读写数 / cache 命中、缺失。
自检与微基准吻合：DDR 读 35.5 周期/次（wait 18.46），写 26.0 周期/次（wait 15.00）。

### 5.3 CoreMark 分解（A3 无 cache，700 迭代）

| 指标 | 数值 |
|---|---|
| cycles / inst | 1,117,843,981 / 201,743,497 |
| CPI | 5.541（A2 为 2.782） |
| DDR 访问 | 39,593,272（56,562/迭代） |
| DDR 等待 | 714,968,024（63.96% 周期） |
| 每次访问暴露代价 | **14.06 周期**（556.6M 额外周期 ÷ 39.6M 次访问） |

结论：A3 的 1.99× 几乎全部来自“每次数据访问多等约 14 周期”，不是带宽。

## 6. D-cache（P2）

| 项 | 实现 |
|---|---|
| 容量/结构 | 512 项 × 32 bit = 2 KB，直接映射 |
| 索引/Tag | index `addr[10:2]`，tag `addr[31:11]` |
| 策略 | 字粒度、写回 + 写分配、按字节使能合并 |
| 缓存范围 | 仅 `0x4xxx`，绕过 `0x4000_0xxx`（魔数/预填区） |
| 命中延迟 | 2 拍 |
| 缺失 | 脏字写回 → 读入 → 安装 |

- 命中率 **99.999%**（800 迭代：45,251,431 hit / 419 miss）。
- 相对无 cache：**2.2386×**；相对 A2：**1.1241×**。
- 为什么比 A2 还快：A2 的数据虽在 BRAM，仍要走 AXI 主桥 + demux + 从机（约 5 拍）；
  cache 命中只需 2 拍，且不占用主桥。
- 注意：写回策略会让 PS/DMA 看到旧数据，后续需 flush/invalidate（或该区域改 write-through）。

## 7. 产物与证据

### 比特流（工作区根目录）

| 文件 | 用途 | md5 |
|---|---|---|
| `a3_700b.bit` | A3 验收 PASS（无 cache，700 iter） | `01E1DD7AD790D07461C5A5E9C564956A` |
| `a2_700b.bit` | A2 基线复测（700 iter） | `E05B53CE204B2AB401C8315EA14A0442` |
| `a3_cache800.bit` | A3 + D-cache（800 iter） | `C2984A7CF0512BD386D056DA64A442B4` |
| `uart_test_current.bit` | 独立 UART 心跳测试 | — |

### 固件（`a3_sw/`）

| 文件 | 说明 | md5 |
|---|---|---|
| `a3_coremark_700b.hex` | A3 验收固件 | `6E870E9E743DD28E67EB31951270E93C` |
| `a2_coremark_700b.hex` | A2 基线固件 | `11C613B5B35C5BEF1258F0950586E23C` |
| `a3_coremark_cache800.hex` | cache 版固件 | `7385FF39512AE017DD6117955E3347AE` |

### 证据

| 位置 | 内容 |
|---|---|
| `evidence/a3_pass_2026-12-12/` | A3/A2 最终 UART 报告、构建日志、hex、MD5SUMS |
| `evidence/p1_perf_2026-12-12/` | 延迟微基准、计数器自检、A2/A3 计数器运行 |
| `evidence/p2_cache_2026-12-12/` | cache 最终报告、700 iter 报告、翻倍故障证据、构建日志 |
| `evidence/a3_coldboot_com5.log` 等 | 冷启动 probe、阶段标记与复位循环证据 |
| `evidence/archive_2026-12-12/` | 排查期历史日志 |

### 代码提交（WSL 仓库 `~/projects/riscv-soc-z7020`）

```
d283564 feat(cache): 512 项直接映射写回 D-cache，A3 CoreMark 70.1 iter/s
4813949 feat(perf): 增加性能计数器与 DDR 延迟诊断固件
ea50ee9 chore(a3): BRAM 初始化默认指向最终 A3 验收镜像
8925ef2 fix(a3): 修正 BRAM 初始化镜像路径，profiling 与板级软复位解耦
b6d2b26 feat(a3): CoreMark 静态数据段迁到 PL DDR 窗口并加 UART 阶段标记
```

## 8. 复现

```bash
# 1) 固件（WSL 仓库）
bash scripts/build_sw.sh coremark -DA3_DDR_DATA -DUART_NO_DBG_MIRROR -DITERATIONS=700
#    A2 基线去掉 -DA3_DDR_DATA；cache 版 -DITERATIONS=800 -DCOREMARK_PERF_COUNTERS

# 2) 导出 hex 到 a3_sw/，rv_bram_dp.v 的 SYNTHESIS 分支指向它

# 3) Vivado 构建（工作区根目录）
HEXNAME=a3_coremark_700b.hex BITNAME=a3_700b.bit \
  vivado -mode batch -source build_scripts/a3_coremark_build.tcl \
  -log build_scripts/a3_700b_build.log -nojournal
#    确认 READMEM_OK=1 BAD=0、write_bitstream Complete!

# 4) 先开 <COM_PORT> 捕获（115200 8N1），再冷启动烧写
xsdb verify/a3_cold_boot.tcl a3_700b.bit a2_win_files/fsbl_v11.elf 3121

# 5) 核对三路 CRC、Correct operation validated、时长 ≥10 s，记录 ticks
```

## 9. 后续方向

1. **cache 维护**：flush/invalidate 指令或寄存器，为 DMA/PS 协同做准备。
   → **P3-1 完成并板卡验收 PASS（2026-12-12 晚），见 §10。**
2. **cache 增强**：2 路组相联 / 4 KB、写缓冲、命中路径再压一拍。
3. **总线增强**：多 outstanding、64-bit HP0、预取（对随机小访问收益低于 cache）。
4. **提频**：当前 WNS 0.819–1.658 ns；到 70 MHz 需流水线优化。
5. **I-cache**：若要把代码搬 DDR、扩大程序规模。
6. **自动化验收**：一条命令完成开 <COM_PORT> → 冷启动烧写 → 抓报告 → 校验 CRC/时长 → 出分。
   → **已完成（2026-12-12 晚）**：`scripts\auto_accept.cmd <bit>`（包装 .ps1，绕执行策略）。
   预检→捕获先行→烧写→校验（三路 CRC/validated/≥10 s/ticks/迭代数可选）→
   iter/s、tick/iter、vs A2 倍数 → 证据归档（evidence/auto_accept/）→ 退出码。
   已对照手动基准验证：maint800 复现 70.098765 iter/s、713,279 tick/iter、1.1241×
   （ticks 与手测仅差 1 周期，inst/acc/hit/miss 全同）。

## 10. P3-1：D-cache 维护（flush/invalidate）——板卡验收 PASS（2026-12-12 晚）

### 实现

- MMIO：写 `0xF000_0054`（bit0=flush 脏行，bit1=invalidate 有效行；写应答等待
  整个扫描完成）、读 `0xF000_0058`（bit0=busy，bit1=done）。FSM 增
  WAIT/SCAN/NEXT/WB 四态对齐同步读；维护写回走主桥，保留 ack 当拍撤 req 修复。
- 顺带修正潜在缺陷：写缺失填充的 tag dirty 位旧版恒 0，新版随 `dc_we` 置位
  （当前 2KB 负载无冲突替换、行为不变；flush 语义正确性的前提）。
- 固件钩子 `COREMARK_CACHE_MAINT_TEST`：数据 init 后、计时窗口前做
  flush+invalidate，随后以冷缓存跑完基准——直接检验"刷回 DDR 的数据可正确重取"。
- 地址无冲突：misc_slv 只译码到 `0x50`，`0x54/0x58` 由 cache FSM 先拦截。

### 构建核验（全部通过）

| 项 | 值 |
|---|---|
| hex | `a3_sw/a3_coremark_maint800.hex`，md5 `1D75255BD16559DDC040F7D794751B5D` |
| bit | `a3_cache_maint800.bit`，md5 `1CA3EFC86C2D876089ADD83CFC6FB121` |
| readmem 硬校验 | READMEM_POINTS_A3_HEX=1、READMEM_OK=1 BAD=0 |
| 时序 | WNS=+1.671 ns，TNS=0，WHS=+0.035 |

### 板卡验收：PASS（2026-12-12 21:00，com5_maint_verify.log）

- 启动链证明（`verify/diag_pl_liveness.tcl`，DDR 取证不依赖 UART）：冷启动全绿
  （g_phase=3、魔数即中、LVL_SHFTR=0xF、FPGA_RST=0），15 s 后物理 `0x10002000`
  呈完整 `core_list_init` 链表指针结构 → PL SoC 经 HP0 写入数据初始化结果。
- 验收报告：`CACHE_MAINT status=0x00000002`（DONE、非 BUSY）；三路 CRC
  `0xe714/0x1fd7/0x8e3a`、crcfinal `0xcc42`（800 iter 预期）、
  `Correct operation validated`、11.412469 s ≥ 10 s、
  **70.098765 iter/s、713,279 tick/iter**。
- 与 cache800 基线对比账目闭合：inst 与总访问数（hit+miss=45,251,850）完全不变；
  miss 419→756（+337 次 invalidate 后冷重填）、wait +6,748 ≈ 337×20 周期、
  tick/iter +8.4 = 6,748/800；iter/s −0.0012%（维护在计时窗外）。
- 插曲：验收一度被 UART 观测路径故障阻塞（三种 bit 均静默，含已知良好对照），
  DDR 取证 + 心跳计数连续累积证明 PL 侧一直在发，根因在 PC 侧接收链
  （CH340/USB/驱动栈），用户物理干预后恢复、一次通过。复盘见
  `evidence/cache_maint_2026-12-12/STATUS.md`。
- git：WSL 仓库 `9338890`（RTL/固件/hex 路径一提交）。
