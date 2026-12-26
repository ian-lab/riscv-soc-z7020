# B1 READY-broadcast 爬速问题调查台账（2026-12-13）

状态：**机制类别已钉死（A9 时钟二值化门控），触发者未定**。本文件是文档修正
（docs/gp0_mailbox_protocol.md §6/§7 代差归因错误更正）与收官提交的唯一素材源。

## 1. 现象定义

- FSBL 诊断块（安全 settle + 12 插桩块 + 广播）在部分运行中遭遇 **~60-100× 减速**：
  标称 7.2-7.4M iter/s → <170K iter/s；episode 内 sharp 转换、可逆、分钟级时长。
- 今日发生率：**爬速受累 ~6/10 跑**（Run B、v4run1、v5、v6、v7、v8），纯快 ~4/10
  （D1、v4run2/ratecurve、v9、+Run A 半快）。

## 2. 关键测量（全部上板实测）

| 量 | 值 | 来源 |
|---|---|---|
| PMCCNTR 使能序列 | PMNC \|= bit0\|bit2 + CNTENSSET(c9,c12,1) bit31；readback 只见 bit0 粘住但计数正常 | v7/v8/v9 nm 暴露 g_pmnc_r0/r1 |
| 自检校准 | delay_loop(100K) → delta=0x895464≈9.00M = **90.0 周期/迭代精确** | v8/v9 g_pm_self_delta |
| 微块标称 | 312.5K 迭代 → 0x1BB770B≈29.06M 周期（93 周期/迭代，含采样开销） | v9 PM_MICRO[0..95] 全一致 |
| 安全大块标称 | 5M 迭代 → 0x1AD27504/...50D ≈ **450.0M 周期，两跑相差 9 周期**（逐周期确定性） | v7/v8 pm_safety[0] |
| CPU 频率推定 | 667MHz（92 周期/迭代 × 7.2-7.4M iter/s；PLL_STATUS 锁相下自洽） | 交叉验证 |
| HB 块间隔（快相） | CHUNK_DT=0x021426AB≈34.88M ticks ×20ns = **0.6976s/块** | v9 snapshot#1 |
| episode 占空比 | v7: ≥420s 墙钟 / ≤0.69s 计数周期 ≈ **≤0.16%**；v8: ≥913s / ≤0.69s ≈ **≤0.08%** | v7/v8 forensics |
| SLCR 稳定性 | 0xF8000108=0x30008、0x168=0x801、0x170=0x00400800 早晚一致 ×3 跑；SCTLR=0x08C50078 静态 | v5-v9 |
| PLL_STATUS(0xF800010C) | 快相全程 0x3F（ARM/DDR PLL locked）；KEY_HIST 96 份零跳变 | v9 |
| 零 JTAG 交互爬速 | v7: ≥420s episode 期间无任何 xsdb 会话/命令（仅 idle hw_server+线缆） | v7 编排 |
| **hw_server 击杀对照** | v9: kill 后 12.2s 内以精确标称速率完成剩余 ~11.5s 工作量（71 微块+12 块+广播全 nominal）→ **服务器 idle 行为排除**；供电与会话解耦确认 | v9 KILL_TIME=12:59:34 vs DONE@capture+27.239s |

## 3. 假设淘汰表

| 假设 | 判据 | 状态 |
|---|---|---|
| ps7_init 时钟代差致慢 | v5/v6 lineage 配置快相 7.17-7.41M iter/s = golden 速率 | **已推翻**（commit 8688621 消息+doc §6 含错误归因，待更正） |
| H-clock（频率下降） | episode 内计数周期预算不变（450M±9）、活跃期速率=标称 | **排除** |
| H-stall-bus（带钟停顿） | PMCNTR 随墙钟冻结（占空比 ≤0.16%）——带钟停顿计数器会走 | **排除** |
| 寄存器被改写 | SLCR 三寄存器早晚一致×3；KEY_HIST 96 份恒定 | **排除**（快相证据；episode 期间待 v10+ 抓现行） |
| 调试器主动 halt | v7 零会话 420s+；且 halt 需显式 resume 才能恢复——观测到自发恢复 | **基本排除** |
| hw_server idle 干扰 | v9 击杀对照：服务器死透照样满速完成握手 | **排除** |
| 供电掉电 | PL 域（UART/app/HB）全程健康；杀进程不断电 | **排除**（全局性掉电形态不符） |
| **A9 时钟二值化门控** | 上述全部测量的唯一自洽解释：关钟全停（PMCNTR 冻）、开钟满速（预算精确） | **机制类别成立，触发者未定** |

## 4. 触发者候选（剩余）

1. **ARM PLL 失锁-重锁事件**（电气原因：电源纹波/晶振）——判别器：episode 期间
   PLL_STATUS bit0 采样。v9 只覆盖了快相（恒 0x3F）。**v10+ 自适应协议正在抓这个。**
2. JTAG 物理信号完整性（线缆常连供电，无法拔线实验）——若 1 排除则嫌疑上升。
3. PS 内部未知自主事件（Zynq-7000 无 DVFS/热节流硬件，理论上不应存在；若 1/2 都排除需重查）。

## 5. Episode 形状备注

- v7/v8 均在 **安全块 0→1 边界**（block 启动后 ~0.7-1.4s）冻结——两跑同点，疑似
  时间触发而非进度触发；v5/v6 冻结点在安全段内不同位置。样本少，不下结论。
- app 侧伪影记录：diag 紧重轮询未消费门铃 → 同一 V7:Ckk 重复刷屏（无害）；
  末块遥测→广播间隔过窄可竞态跳过 C0B（记录在案，不影响结论）。

## 6. 运行清单（今日，按时间）

| 跑 | 配置 | 结果 |
|---|---|---|
| Run A/B | v3 半快/爬速 | B: chunk=2 @+167s 爬速 |
| D1 | delay5 快配置 | 快 ~35s |
| v4run1/2 | 快配置 | run1 爬速(chunk=2 @+150s)；run2/ratecurve 快 <26s FULL_HANDSHAKE_PASS |
| v5/v6 | lineage+HB 时间轴 | 安全段爬速(92-250s)→块相快 7.17/7.41M iter/s；v6 PMCCNTR dead(bit2-only) |
| v7 | +PMNC 诊断/遥测 | 安全段爬速 ≥420s 零 JTAG；pm_safety[0]=450M 钉死预算不变 |
| v8 | +SLCR 窗口/app 无限续等 | 爬速 ≥913s；校准 90c/i 实锤；窗口仅采到 chunk0 一份 |
| v9 | 微块+PLL_STATUS/击杀测试 | **纯快跑**：96 微块全 nominal、击杀后 12.2s 满速完成、遥测通道端到端验证 |
| v10 iter#1+ | v11 ELF（块级 key 采样）自适应抓 episode | 进行中 |

## 6b. v10 迭代记录

### iter1（~13:05，pwsh-5d5e0e5c1ff8403a）：FAST_NO_EPISODE，但有两个意外收获

- 全程标称：96 微块 nominal、12 块 CHUNK_PM≈450.0M±jitter、CHUNK_DT=0.675s、
  KEY_HIST 96 份 + **CHUNK_KEY 12 份全恒定**（ctrl=0x28008/fdiv=0x30008/
  PLL_STATUS=0x3F/div=0x801，零跳变）→ 快跑全时间线寄存器层面干净。
- 遥测链再次端到端验证：V7:C00-C0A（C0B 又被末块→广播竞态跳过，复现 v9 观察）、
  READY(seq=1,pay=00010001)/ACK/HB LIVE/DONE @capture+27.139s。
- **收获①（校准）**：快照#0 halt 落在 micro 20 执行中，恢复后 PM_MICRO[20]=nominal
  → **PMCNTR 在调试 halt 期间冻结（halt 门控时钟实锤）**，且 halt 时长不污染 delta。
- **收获②（新现象）**：**PM_MICRO[23]=0x031F61CD≈52.46M 周期 = 标称 1.8×**
  （多出 23.4M 周期 ≈ 35ms@667MHz），孤立单个微块、邻块全部 nominal、该窗口内
  零 JTAG 交互、自发恢复。= 快跑内部的**微型瞬时膨胀事件**——可能是大 episode
  的微观 cousin（带钟停顿形态？）。后续迭代统计其出现率；若与大 episode 同机制
  则是重要线索。
- 今日发生率更新：纯快 ~5/11（v9、iter1 加入），爬速受累 ~6/11。

### iter2（~13:02，pwsh-ebfcae5c9f0643cd）：FAST_NO_EPISODE，全干净

- 96 微块全 nominal（±0x30 jitter）、**无 iter1 式膨胀异常**（→ 该现象为散发非系统）。
- CHUNK_PM 全 ≈450.0M nominal；CHUNK_DT=0.675s；KEY_HIST 96 份 + **CHUNK_KEY 12 份
  全恒定**（PLL_STATUS=0x3F 全程零跳变，spill 73eb7d0bc2d9 L1299-1347 复核）。
- 遥测链第三次端到端验证（DONE @capture+30.9s）。锚点快照 halt 又落在 micro≈20
  （xsdb 取证时长确定性好）。
- 证据卫生小事故：iter1 的 .log.ts/.log.stop 因改名模式笔误未归档被 iter2 覆盖
  （iter1 完整数据仍在 job spill 68498ffe0afc 中，无损结论）；ps1 已参数化 -Iter
  并修正清理逻辑。

### ★ 重要时间相关性观察（待 iter3+ 检验）

- **旧 hw_server 实例时代**（晨间至 12:54，跑了数十次 xsdb 连接）：爬速高发
  （v5-v8 四跑中三跑受累 + 上午 Run B/v4run1）。
- **12:59 v9 击杀并重启 hw_server 后**：v9/iter1/iter2 **连续 3 跑全快**。
- 两种读法：(a) 随机（P(3连快)≈0.1，若 p(fast)≈0.45）；(b) **旧实例累积状态
  （泄漏的 target handle/线程/JTAG 链状态）是 episode 触发者，重启清除了它**。
- 注意逻辑边界：v9 击杀测试证明的是"服务器死亡不阻止满速完成"，并未证明
  "旧实例不会诱发 episode"——后者正是本观察指向的问题。
- 判别：继续在新实例上迭代。若 6-8 连快仍无 episode → (b) 权重急升，且
  "定期重启 hw_server"成为实用缓解措施；若 episode 复现 → (a)，回到电气层排查。

### iter3（~13:10，pwsh-6c05bfc3006c4489）：FAST_NO_EPISODE —— **新实例 4 连快**

- 全 nominal：96 微块（最大 jitter 0x1BB774D，无 iter1 式膨胀）、CHUNK_PM≈450.0M、
  CHUNK_DT=0.675s、KEY_HIST/SLCR_WIN 恒定、DONE @capture+25.5s（今日最快）。
- 锚点 halt 又落 micro≈19-20（取证时长确定性极好）。
- 统计：若 p(快)≈0.45-0.5，4 连快概率 ≈4-6%——旧实例时代爬速高发 vs 新实例
  4/4 全快的相关性持续增强（注意：旧实例并非总爬——D1/v4run2 亦快，故表述为
  "episode 只出现在旧实例存活期"而非"旧实例必爬"）。
- iter4-6 链式跑已启动（同一服务器实例连续冷启动，保持"新实例"常量累积连快样本；
  任一迭代走 EPISODE 路径即自动执行击杀重叠实验）。

### iter4-6（~13:12-13:20，pwsh-55d18aba59c1413b）：三连快 —— **新实例 7 连快**

| iter | DONE@capture | V7 行数 | 码覆盖 | 备注 |
|---|---|---|---|---|
| 4 | +31.7s | 4515 | C01-C0A | stdout 头部被截断，判读自 UART 日志恢复 |
| 5 | +28.7s | 4370 | C01-C0A | 同上 |
| 6 | +31.0s | 4371 | C01-C0A | 快照全对：step=7/micro=96/chunk=12/bc=1 |

- C0B 缺失第 3 次复现（末块遥测→广播竞态，系统性伪影，记录在案）。
- **统计**：若 p(快)≈0.45-0.5（今日混合率），7 连快概率 ≈0.4%-0.8%——随机解释
  已很吃力。旧实例时代（含晨间数十次使用）爬速高发 vs 新实例 7/7 全快。
- 下一步：继续链式迭代 = 对新实例的**忠实老化**（每次迭代都是完整冷启动序列，
  与旧实例经历的使用模式相同）。两个出口都有收获：
  (i) 连快突破 ~10-12 → "重启 hw_server"缓解措施实证成立，根因表述为
  "长寿命实例累积状态"（机制级证明留档为开放项）；
  (ii) 中途 episode 复现 → 自适应协议当场抓现行（击杀重叠窗 + PLL_STATUS
  微块采样），同时得到老化阈值估计。

### iter7-9（~13:22-13:30，pwsh-7ae2f90e1d764f6e）：三连快 —— **新实例 10 连快**

| iter | DONE@capture | V7 行 | 码覆盖 |
|---|---|---|---|
| 7 | +30.6s | 4376 | C01-C0A |
| 8 | +27.0s | 4369 | C01-C0A |
| 9 | +29.1s | 4382 | C01-C0A |

- **统计**：P(10 连快 | p≈0.45-0.5) ≈ **0.03%-0.1%**——随机解释基本死亡。
  旧实例时代爬速高发 vs 新实例 10/10 全快（12:59-13:30，~35min，10 次完整
  冷启动序列）。
- 诚实边界：①相关≠机制证明（hw_server 内部是黑盒）；②时段混杂未完全排除
  （但晨间快/爬分钟级交替不符合慢漂移形态）；③旧实例也非必爬（D1/v4run2
  快）——表述为"episode 只出现在旧实例存活期且高发"。
- iter10-12 链已启动（pwsh-7ae2f90e1d764f6e 后续）：继续忠实老化；若冲到
  13-15 连快仍干净 → 缓解措施结论加固为"至少 N 次使用清洁"。
- **并行推进收官**：文档修正（代差归因错误+本发现）不占板卡资源，先行起草。

### iter10-12（~13:33-13:45，pwsh-b8550fb6edbb4a60）：三连完签；iter10 深度平反

| iter | DONE@capture | V7 行 | 备注 |
|---|---|---|---|
| 10 | **+49.1s**（异常） | 4844 | 深查后平反，见下 |
| 11 | +30.9s | 4427 | 正常 |
| 12 | +33.7s | 4452 | 正常 |

**iter10 平反过程（方法论样板）**：
- 表面异常：DONE @+49.1s vs 典型 +27-33s；C0A 批次(+27.856)→READY(+49.109)
  间 21.3s UART 全静默（无 V7 风暴、无 POLL）。
- 判别数据①：**全部 12 块 dt payload 精确标称 0.675s**（FSBL 侧 PL 心跳测量，
  对宿主投递完全免疫）→ 无任何块内节流。
- 判别数据②：ts 批次直方图 +11.262×2 / +20.268×1 / +21.268×16 / +21.363×65 /
  +22.304×635 / +27.856×3745 / **+49.109×391**；末批成分 = ~387 条重复 C0A
  风暴线 + READY/ACK/HB/DONE → **app 在整个"静默窗"内活着且持续打印**，
  只是宿主侧串口投递停摆 ~21.3s，缓冲一次性倾泻。
- 结论：iter10 = **宿主侧串口投递停顿伪影**（CH340/USB/驱动/capture 读取端），
  真实完成时刻 ≈+29-30s（正常）。非 A9 episode、非 FSBL 停顿、非 GP0 挂死。
- 早期区 C00/C01 首现 +21.3/+22.3 vs 典型 +18：或为投递滞后余波或真实 ~3-4s
  轻微拉长，UART 单侧不可判（OCM 快照被 stdout 截断丢失——已修 ps1）。
  两种读法下可测预算均 nominal，不计 episode。
- **新伪影类入册**：宿主串口投递停顿。检测规约：DONE 墙钟异常时先查 dt
  payload（免疫）与批次成分，不得单独以墙钟遥测定性。

**统计修订**：新实例 = **12 跑 12 完签、零严重 episode**。旧实例时代严重
episode 发生率 ~6/11。P(0/12 | p≈0.5) ≈ 0.02%——服务器状态相关性显著增强。

**工程加固**：b1_v10_run.ps1 取证 dump 改为 Tee 落盘
evidence/b1_v10_iterN_forensics.txt（防 stdout 截断再丢 OCM 数据）；iter14/15
起生效。确认批 iter13-15 已启动（pwsh-a9f84079f70c49a3）。

### iter13-15（~13:47-13:57，pwsh-a9f84079f70c49a3）：三连完签 —— **终态 15/15**

| iter | DONE@capture | 判定 |
|---|---|---|
| 13 | **+40.0s**（异常） | 平反：与 iter10 同签名宿主串口投递停顿 |
| 14 | +27.8s | 正常 |
| 15 | +29.4s | 正常 |

- **iter13 平反**：dt payload 全标称 0.675s；末批(+40.019×701)= C09×241+C0A×455
  风暴延续+裸片段+READY/ACK/HB/DONE——app 全程存活打印，宿主投递停摆 ~16s
  （+23.9→+40.0），真实完成 ≈+24-25s 正常。非 episode。
- **观察（n=2，不定论）**：两次伪影跑（iter10、iter13）均为各自链的首迭代——
  或与链启动期宿主活动/链间空闲有关（USB 电源管理？）。实用规约：链首跑的
  DONE 墙钟存疑时一律用 dt payload 交叉核对。
- **终态统计**：新实例 **15 跑 15 完签、零严重 episode**（P(0/15|p≈0.5)≈0.003%）；
  2 例 UART 投递伪影均按方法论平反。旧时代严重发生率 ~6/11 对照不变。
- **取证编码事故**：Add-Content 头(ASCII)+Tee 转储(UTF-16LE 无 BOM)→混合编码
  文件（iter14/15，头部奇数长度致整文件配对错位）。ps1 已改
  [IO.File]::AppendAllText 统一 ASCII；存量两文件经段感知解码器转换修复
  （b1_fix_forensic_encoding.ps1，g_* 命中验证通过）。
- 文档补丁定稿 streak=15，待应用仓库+提交。

## 7. 产物指纹

- mb_diag_tlm.bit (v7): MD5 55CB2002C2B3CFCE683F826D23320781
- mb_diag_tlm2.bit (v8/v9/v10+ 复用): MD5 28D685EF7EABCCC07A9FA6FE3BC3E049
- a3_sw/mb_handshake_v8.hex: MD5 27581407a8e90bb569c76925b1a7b6b9 (text=10132)
- fsbl_ready_v{5,6,7,8,9,11}.elf: workspace verify/（staging 构建脚本可复现）
- 证据日志: evidence/b1_v{5,6,7,8,9,10}_*.log(.ts)

## 8. 收官待办（机制定论后执行）

- [x] docs/gp0_mailbox_protocol.md §6/§7 更正代差归因错误 + 补 v5-v11 发现
      —— 已完成：提交 `26d4967`（docs-only，+52/-8；附带 mode 755→644，
      原子写副作用，对 .md 而言 644 更正确，如需还原另行处理）。
- [x] rv_bram_dp.v 指针还原 a3_coremark_maint800.hex —— 已完成（git checkout，
      L42 核验指回 maint800；工作树全净，HEAD=26d4967）。诊断态可经
      staging/b1_v8_pointer.sh 一键复现。
- [ ] staging mb_handshake.c 与仓库副本差异处置（诊断分支去留决定）——用户决策
- [ ] 诊断资产（ELF/tcl/ps1/py）提交范围决定——用户决策（建议：台账+脚本类
      轻量入库，二进制 ELF/bit/log 留 workspace）
- [ ] AGENTS.md 三处过时标记（此前已 flag）——需用户授权后修改
- [ ] 生产 READY 广播推广冻结解除评估——settle 预算问题已解（标称速率可靠
      折算 + hw_server 新鲜度规则），待用户决策

## 9. 调查终态结论（2026-12-13 ~14:05）

- **机制类别：定案**——A9 时钟二值化门控。证据：周期预算跨跑不变
  （450.0M±9 / 90.0 c/i 精确）、episode 占空 ≤0.08-0.16%、寄存器层面全程
  干净（SLCR×3 跑一致、PLL_STATUS 恒 0x3F ×108+ 份采样）、四项排除成立。
- **触发者归属：强相关，未达机制证明**——严重 episode 仅现于旧 hw_server
  实例存活期（~6/11 跑）；击杀重启后新实例 15/15 完签零严重 episode
  （P≈0.003%）。hw_server 内部为黑盒，机制级证明不可得（开放项①）。
- **电气层未完全排除**（开放项②）——仅当新实例下 episode 复现时可检验；
  v11 固件已内置 PLL_STATUS 微块盲采，复现即取证。
- **伪影类两枚入册**：宿主串口投递停顿（iter10/iter13，检测规约=dt payload
  交叉核对）；C0B 末块遥测竞态缺失（系统性，无害）。
- **操作缓解（实证）**：关键跑前重启 hw_server；跑协议纳入新鲜度规则。
- 方法论沉淀：自适应击杀重叠协议（v10 ps1）、OCM 微块戳取证（v11 ELF）、
  批次直方图+payload 平反法（iter10/13 样板）、混合编码段感知转换。

## 10. 收官决策记录（2026-12-13 ~14:15，用户授权"按你的判断都做"）

1. **mb_handshake.c 诊断分支处置**：入库为独立文件 `sw/apps/mb_handshake_diag.c`
   （banner 注明与生产版差异/来源 hex/构建方式/仅限诊断）；仓库 `mb_handshake.c`
   生产版不动。
2. **诊断资产入库**：文本类资产镜像入仓库 `verify/diag_b1_throttle/`（台账、
   取证 tcl、编排 ps1、v11 patch+build 脚本、v9 分析 py、v8 app 构建+指针 sh）；
   二进制 ELF/bit/证据日志继续留 workspace（verify/staging、evidence/、a3_sw/）。
3. **AGENTS.md 过时修正**（workspace 侧文件，git 外）：三处——P4 状态
   （进行中/卡点→已闭环+提交链）、待处理风险段（魔数门控已缓解+残余适用范围）、
   里程碑（补 2026-12-13 条目含解冻决定）。
4. **生产 READY 广播推广：冻结解除**。前置清单（下一阶段工作包，本记录不
   等于开工）：①生产 FSBL 变体=lineage main+广播块形态，settle 预算按标称
   速率（90 c/i @667MHz）折算加裕量，墙钟 ≥6 s 纪律保留；②跑协议纳入
   hw_server 新鲜度规则（关键跑前重启）；③独立板级验收：多跑覆盖健康窗口，
   UART/GP0-force-probe/OCM 三重证据；④v11 取证固件与本台账归档为节流复现
   预案（复现即按 §6b 方法论抓现行）。

### 10b. 生产推广执行记录（2026-12-13 ~15:50，B2 验收 PASS 收官）

§10 前置清单四项全部执行并闭合（工作包=生产 FSBL 并入 READY 广播）：

1. **settle 预算**：v12 FSBL 迭代计数式 delay_loop×12 ≈ 标称 8.1 s @667MHz
   （90 c/i 折算+裕量），墙钟 ≥6 s 硬纪律保留；实测 3 跑 Δ=8.948~9.018 s 全达标。
2. **hw_server 新鲜度规则**：编排脚本 scripts/b2_board_accept.ps1 内置每批自杀重启
   （批次开跑前新实例），已纳入跑协议。
3. **独立多跑验收**：3 次冷启动跑 × 三重证据（UART 全链 / GP0 -force 活体探针 /
   OCM 取证）全绿，B2_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS；证据目录 workspace 侧
   evidence/b2_ready_prod_20261213_{150656,153923,154237}/，文本资产镜像入仓库
   verify/b2_ready_prod/。
4. **v11 取证固件预案**：已在本目录入案（§10 项 2），无需额外动作。

产物与提交：补丁器 scripts/patch_fsbl_main_ready.py + 构建配方 scripts/build_fsbl_ready_v12.sh
（提交 756c153）；产物 fsbl_ready_v12.elf MD5 b08049182d19b83f2262d379f79779f6
（workspace verify/）；载波 bit=_archive/bits/mb_handshake_demo.bit（只读复用，
MD5 f84e3b4cec0665684f5c34f8f46236b5）。

事件与更正（诚实记录，均非 DUT 缺陷）：
- 载波误选（首次尝试 run1 用 a3_cache_maint800.bit，早于 P4 mailbox 硬件）致 FSBL
  冻结于首次 GP0 访问——代理失误，已纠正；同时暴露旧取证 tcl `$got(want$want)`
  数组引用 bug（重写版 b2_v12_forensics.tcl 已修复）。
- 同次尝试 run2 FPGA DONE 引脚未拉高（FPGA_FAIL），随后 PS 侧 DAP 卡死（DAP status
  30000021、APU 不枚举；PL xc7z020 在位）；软件恢复手段穷尽（hw_server 重启 ×2、重连
  循环、显式选目标、jtags 刷新、USB/PnP 排查、PL 重配置诊断——PL 通路健康但 APU 仍
  缺），用户物理断电重启后恢复。归属板级状态问题；入册为 JTAG 链类事件已知风险
  （完整时间线见证据目录 WEDGE_INCIDENT_NOTE.md）。
- 批次一 UART 判定 False 根因=编排期望串大小写 bug（`pay=41434B31` vs C `%08x`
  实际小写 `41434b31`），硬件侧全绿；修复后复跑 3/3 PASS。
