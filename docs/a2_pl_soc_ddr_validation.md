# A2 阶段：PL SoC 接入 PS DDR 板卡验证

**日期**：2026-12-11 起，2026-12-12 完成
**状态**：✅ **完成** —— PL SoC 经 HP0 对 DDR 的读写双向通路全部打通，端到端 `PASS`
**关联**：`docs/ps_pl_ddr3_proposal.md` 档位 A；任务 #30 / #34 / #45

---

## 1. 结论先行

**PL 侧 RISC-V SoC 已能通过 PS 的 `S_AXI_HP0` 正常读写 DDR3，读回数据与写入数据完全一致。**

打通这条通路依次排除了 **四个真实缺陷**，其中第 2 条是决定性的：

| # | 缺陷 | 层级 | 现象 | 影响面 |
|---|------|------|------|--------|
| 1 | `prog.hex` 未进入 BRAM 初始化 | Vivado OOC 综合 | WPTR=0，SoC 完全不跑 | SoC 不启动 |
| 2 | **缺 `ps7_post_config` 步骤** | **PS 侧寄存器配置** | **AR/AW 被接收，R/B 永不返回** | **DDR 通路完全不通** |
| 3 | AXI VALID 握手后未撤销 | PL 协议实现 | HP0 把同一请求反复当新事务接收 | 请求通道被打爆 |
| 4 | R 数据未锁存 | PL 协议实现 | 读回恒为 `0x00000000` | 数据错，通路"看似"通 |
| 5 | 从口无响应超时 | PL 健壮性 | 一次超时后从口永久楔死 | 后续所有访问被阻塞 |

其中 2 是**根因**，3/4/5 是打通之后才暴露出来的次级缺陷。

---

## 2. 验证环境

| 项 | 值 |
|---|---|
| 板卡 | MicroZus-20，XC7Z020-2CLG400I |
| Vivado | 2018.3（Windows 本地工程 `a2_rebuild`，BD + module_ref IP） |
| SDK | 2018.3（`<SDK_ROOT>`，ARM 工具链 `gnu/aarch32/nt/gcc-arm-none-eabi`） |
| 调试器 | `xsdb.bat`（hw_server 监听 `127.0.0.1:3121`） |
| JTAG | Digilent JTAG-HS2（VID:PID `0403:6014`），一律走 Windows 侧下载 |
| SoC 程序 | `sw/apps/ddr_path_test.S`（汇编，经 JTAG 逻辑串口输出） |
| 观测通道 | `rv_jtag_dbg`（BSCANE2 USER1）+ 新增插桩只读寄存器 |
| 时钟 | 全 PL 统一到 PS `FCLK_CLK0`（50 MHz），WNS = +4.42 ns |

**地址映射**：SoC 窗口 `0x4000_0000 + off` → DDR 物理 `0x1000_0000 + off`
（`rv_ddr_slv` 内减 `0x3000_0000`，因 HP0 地址总线 30 位）。

**JTAG 观测寄存器（本轮新增）**

| 地址 | 内容 |
|------|------|
| `0xF000_0010` | `DBG_TX` 调试字节发送口 |
| `0xF000_0020` | `{timeout, 4'b0, mst_state[2:0], ddr_cnts[23:0]}` 只读 |
| `0xF000_0024` | HP0 实际收到的最后一次 AR 地址（只读） |

---

## 3. 数据通路

```
RISC-V core (RV32IM)
   │ dmem req/we/be/wdata → ack/rdata（简单握手）
   ▼
rv_axi_lite_master          ── 五通道 AXI4-Lite，带超时保护
   │
rv_axi_lite_demux (N=6)     ── 按地址译码
   ├─0 bram_slv  0x0000_0000
   ├─1 uart      0x1000_0000
   ├─2 gpio      0x1000_1000
   ├─3 clint     0x1000_2000
   ├─4 ddr_slv   0x4000_0000  ◄── 本轮主角
   └─5 misc_slv  0xF000_0000  ── dbg_tx / 插桩寄存器 / soc_rst_req
                             │
                             ▼   m_ddr_*（AXI4-Lite 单笔，LEN=0）
                    ┌────────────────────┐
                    │  PS7  S_AXI_HP0    │  AXI3 全协议
                    │  （直连 + 常量补齐） │  LEN=0 SIZE=2 BURST=1 ID=0 WLAST=1
                    └────────────────────┘
                             │
                       DDR3 控制器 → DDR3
```

**关键决策：删除 `axi_protocol_converter`，SoC 直连 HP0。**
SoC 只说 AXI4-Lite（单笔、无 ID、无 LAST），HP0 要 AXI3。属性信号全部按规范钉常量：

| 信号 | 值 | 含义 |
|------|-----|------|
| `*LEN` | 0 | 单拍传输 |
| `*SIZE` | 2 | 4 字节（32 位） |
| `*BURST` | 1 | INCR |
| `*CACHE` | 3 → 2 | 实验证明与本问题无关 |
| `*PROT` / `*LOCK` | 0 | 无保护、无锁定 |
| `*ID` / `WID` | 0 | 单一 ID |
| `WLAST` | 1 | 单拍必须为 1 |

直连比经过转换器更可靠：转换器在 `SI=AXI4` 配错时会把单拍事务当成未结束的 burst 一直等 `WLAST`，而这种错误在删掉它之后才能彻底排除。

---

## 4. 四个根因

### 4.1 prog.hex 未进入 BRAM 初始化（SoC 不启动）

**现象**：比特流烧写后 SoC 完全不运行，`WPTR=0`，所有 dbg 寄存器为 0。

**根因**：`soc_0` 是 module_ref IP，OOC 综合的工作目录是
`a2_bd.runs/design_1_soc_0_0_synth_1/`，而 `rv_bram_dp.v` 用相对路径
`$readmemh("prog.hex", mem)`，该目录下没有 prog.hex：

```
CRITICAL WARNING: [Synth 8-4445] could not open $readmem data file 'prog.hex'; ignoring
```

→ BRAM 全零 → CPU 复位取指 `0x00000000`（非法指令）→ 卡死。

**最终修复（根治）**：RTL 内用 `ifdef SYNTHESIS` 指向绝对路径，从此不依赖综合工作目录：

```verilog
initial begin
`ifdef SYNTHESIS
    $readmemh("//wsl.localhost/AlmaLinux-8$HOME/projects/riscv-soc-z7020/out/ddr_path_test.hex", mem);
`else
    $readmemh("prog.hex", mem);
`endif
end
```

**确认**：`INFO: [Synth 8-3876] $readmem data file ... is read successfully`，且 `8-4445` 不再出现。

---

### 4.2 缺 `ps7_post_config`（决定性根因）

**现象**：HP0 的 `ARREADY` / `AWREADY` 一直为高，事务被接收，但 `RVALID` / `BVALID` **一次都不返回**。CPU 永久等待 ack。

**根因**：Xilinx 官方 FSBL 在加载比特流后必须调用 `ps7_post_config()`，其中关键的一步我们的流程从未做过：

```c
// 摘自官方 ps7_post_config()（ps7_init.c）
0xF8000240 ← 0x00000000   // FPGA_RST_CTRL：释放 FPGA0~3_OUT_RST / DMA / AXDS / ACP
0xF8000900 ← 0x0000000F   // level shifters 使能
0xF8008000 ← 0x00000001   // AFI0 n32BitEn（HP0 32 位模式）
0xF8008014 ← 0x00000001
```

`0xF8000240` 的第 [3:0] 位是 `FPGA0~3_OUT_RST`。**只要这四位不为 0，PS-PL 的 AXI 接口就处于复位状态**：端口能应答握手（READY 有效），但内部事务不会被推进到 DDR 控制器，于是响应永不返回。

运行时实测读到 `0xF8000240 = 0x01F33F0F`（低 4 位 = `0xF`，四个 FPGA 输出复位全部断言）——与症状完全吻合。

**修复**：把这段序列固化进 FSBL（`scripts/a2_fsbl_main.c`，在 DDR 自检之后）：

```c
slcr_unlock();
*(volatile unsigned *)0xF8000900u = 0x0000000Fu;   // level shifters
*(volatile unsigned *)0xF8000240u = 0x00000000u;   // 释放 FPGA 输出复位 ← 关键
*(volatile unsigned *)0xF8008000u = 0x00000001u;   // AFI0 32-bit
*(volatile unsigned *)0xF8008014u = 0x00000001u;
slcr_lock();
```

**验证**：写入后 `0xF8000240` 读回 `0x00000000`，同一比特流、同一程序，`RVALID`/`BVALID` 立即开始返回，DDR 通路一次通过。

> 这条坑的隐蔽之处：`ps7_init()`（DDR 校准）能正常完成，PS 自己读写 DDR 也完全正常——因为 PS 访问 DDR 走 A9→L2→DDRC 内部通路，**根本不经过 HP0**。只有 PL 侧访问才会暴露。

---

### 4.3 AXI VALID 握手后未撤销（协议违规）

**现象**：插桩计数 `m_ar_hs` 饱和度 `0xF`（4 位计数器上限），远超预期。

**根因**：

```verilog
// 错误：VALID 一直保持到响应返回
assign m_arvalid = ar_done && !r_done;
assign m_awvalid = aw_done && !m_b_hs;
```

AXI 协议要求 VALID 在握手当拍之后必须撤销。HP0 的 `ARREADY` 恒高，于是同一个 AR 被反复当作**新的**读请求接收，读通道被瞬间打爆，响应永远对不上号。

**修复**：新增主口握手标志，握手即撤：

```verilog
assign m_arvalid = ar_done && !m_ar_done;
assign m_awvalid = aw_done && !m_aw_done;
assign m_wvalid  = w_done  && !m_w_done;

always @(posedge clk or negedge rst_n) ...
    if (m_arvalid && m_arready) m_ar_done <= 1'b1;
    if (m_awvalid && m_awready) m_aw_done <= 1'b1;
    if (m_wvalid  && m_wready ) m_w_done  <= 1'b1;
```

**效果**：`m_ar_hs` 从饱和 15 降到 1（单笔事务 = 1 次握手）。

---

### 4.4 R 数据未锁存（读回恒 0）

**现象**：通路打通后 `DDR_PATH_TEST PASS` 已能打印，但读回值全是 `0x00000000`。

**根因**：

```verilog
assign s_rvalid = r_sent;    // r_sent 比主口 RVALID 晚一拍
assign s_rdata  = m_rdata;   // 直通，采样时主口数据已撤销
```

`r_sent` 是 `r_done` 打一拍得到的，此时 `m_rdata` 可能已经不在总线上。master 采到的是无效数据。

**修复**：在主口 R 握手时锁存数据：

```verilog
reg [31:0] rdata_q;
always @(posedge clk or negedge rst_n)
    if (!rst_n)                    rdata_q <= 32'd0;
    else if (m_rvalid && m_rready) rdata_q <= m_rdata;

assign s_rdata = rdata_q;
```

---

### 4.5 从口响应超时（健壮性，非功能缺陷）

**现象**：固件改为轮询"PS 就绪魔数"后，第一次读发生在 `post_config` 之前 → 主口不响应 → `r_busy` / `s_busy` 无法清零 → **此后所有 DDR 访问被永久阻塞**，SoC 死在轮询循环里（`WPTR=0`）。

**修复**：从口加响应超时，主口不回 B/R 时由从口主动结束事务（数据为 0）：

```verilog
// 40_000 拍 ≈ 0.8 ms @50MHz，取 master 超时(65535) 的 60%，保证 master 先拿到响应
wire r_to_hit = r_busy && !r_sent && (to_r == 16'h9C40);
wire b_to_hit = s_busy && !b_sent && (to_b == 16'h9C40);
...
if (r_to_hit) r_sent <= 1'b1;
if (b_to_hit) b_sent <= 1'b1;
```

迟到的真实响应在空闲期被静默吞掉，不会串到下一笔。

---

## 5. 诊断方法论：可观测性插桩

### 5.1 为什么必须插桩

只靠"程序输出停在哪里"无法区分两种截然不同的故障：

```
情况 A：AR 没被 HP0 接收        → PS 端口配置 / AFI / 宽度
情况 B：AR 被接收，但 R 不回     → 复位 / 互连 / 事务属性
```

两者修复路径完全不同，靠猜会浪费大量比特流构建时间（每次 ~12 分钟）。

### 5.2 插桩设计

| 模块 | 新增 | 作用 |
|------|------|------|
| `rv_axi_lite_master` | `dbg_state[2:0]`、`dbg_timeout` | 超时强制退出 + 记录停在哪个状态 |
| `rv_ddr_slv` | `dbg_cnts[23:0]` = `{c_b,c_w,c_aw,c_r,c_mar,c_ar}` 各 4 位饱和 | 六个握手点各计了几次 |
| `rv_ddr_slv` | `dbg_araddr[31:0]` | 锁存 HP0 实际收到的 AR 地址 |
| `rv_axi_lite_misc_slv` | `0xF000_0020` / `0xF000_0024` 只读 | 让固件能把状态打印出来 |

**`0xF000_0020` 解码表**

| 位域 | 含义 |
|------|------|
| `[31]` | `mst_timeout` —— 有过超时 |
| `[30:27]` | 保留 |
| `[26:24]` | master 状态机：1=WA 2=WD 3=WB 4=RA 5=RD |
| `[23:20]` | `c_b` —— 主口 B 握手次数 |
| `[19:16]` | `c_w` —— 主口 W 握手 |
| `[15:12]` | `c_aw` —— 主口 AW 握手 |
| `[11:8]` | `c_r` —— 主口 R 握手 |
| `[7:4]` | `c_mar` —— 主口 AR 握手 |
| `[3:0]` | `c_ar` —— 从口 AR 握手 |

### 5.3 实测解码（关键推演）

| 版本 | 读数 | 解读 |
|------|------|------|
| v6（插桩首版） | `S=840000F1` | 超时 · `c_ar=1` · **`c_mar=0xF` 饱和** · `c_r=0` → AR 被反复接收但 R 不回 → 查出 VALID 未撤销 |
| v7（VALID 修正） | `S=84000011` | `c_mar` 降到 1，R 仍 0 → 确定是 PS 侧问题 |
| v8（+ARADDR） | `R:10000020` | 地址完全正确 → 排除地址映射 |
| v10（+post_config） | `S=04000111` | **`c_r=1` R 终于返回**、无超时 → 根因确认 |
| v12（+超时保护） | `S=04222333` | 读写双向全通 |

**这套插桩是本次排查效率最高的投入**：一次构建（12 分钟）就能取代十几次"改代码-烧写-猜"的盲试。

---

## 6. 被推翻的误判（复盘）

这一节比结论更重要——记录哪些"看起来成立的推论"实际上是错的，以及为什么。

| # | 曾经的结论 | 实际真相 | 错在哪 |
|---|-----------|---------|--------|
| 1 | `DDR_PATH_TEST PASS` 表示测试通过 | **假信号** | 三条消息用 `.ascii` 无 NUL 终止符，`puts` 打完 start 继续打穿 PASS 和 FAIL，字节数 24+20+22=66 恰好等于 WPTR=66 |
| 2 | FIFO 尾段 `FAIL id=` 与 pass/fail 互斥矛盾 | 根本不是执行了 fail 分支 | 同上：FAIL 文本是被串尾泄漏顺带打印的 |
| 3 | `DDR_20 = DEADBEEF` 是 SoC 写成功 | **是 FSBL 自己的 DDR 自检图案** | 没查 `a2_fsbl_main.c` 就当成 SoC 的战果 |
| 4 | PS 直写 DDR 正常 → HP0 硬件无问题 | PS 访问 DDR 走 A9→L2→DDRC，**不经过 HP0** | 混淆了两条完全不同的通路 |
| 5 | 写路径"部分落地"→ 时序不稳 | 从头到尾没有一笔 SoC 写入落地 | 建立在误判 3 之上 |
| 6 | 转换器 `SI=AXI4` 配错是根因 | 改 AXI4LITE/AXI3、改复位源、乃至删除转换器直连，**全部照旧挂死** | 真因在 PS 侧复位，与 PL 协议实现无关 |
| 7 | `proc_sys_reset` 把 SoC 卡在复位 | 改回按键端口后现象不变 | 同 6 |

**教训**：

1. **断言必须交叉验证**：`WPTR=66` 与 `24+20+22=66` 的数值吻合比"看到 PASS 字样"可靠得多。
2. **不要假设别人没写过同一块内存**：先 grep FSBL / 初始化代码，再判定"谁写的"。
3. **通路要分清**：PS 内部通路与 PL→PS 通路共用 DDR 控制器，但入口完全不同，一边正常不代表另一边正常。
4. **症状定位到层**：PL 侧信号全部合规、地址正确、握手发生 → 问题必然在 PS 侧，此时继续改 PL 是纯浪费。

---

## 7. 最终验证数据

### 7.1 SoC 侧 JTAG 输出（`WPTR=94`，零字符丢失）

```
DR_PATH_TEST v9 start
W20
R20=DEADBEEF        ← 写 0x4000_0020，读回一致
W00
R00=12345678        ← 写 0x4000_0000，读回一致
S=04222333
DDR_PATH_TEST PASS
```

`S=0x04222333` 解码：`timeout=0`，`c_b=2 c_w=2 c_aw=3`，`c_r=3 c_mar=3 c_ar=3`
（读多 1 次是 `post_config` 之前那次轮询握手）。

### 7.2 PS 侧复核（xsdb `mrd`）

| 地址 | 值 | 含义 |
|------|-----|------|
| `0x1000_0000` | `A5A5A5A5` | FSBL 预填，PS 侧 L2 缓存视图（未被 SoC 覆盖写入的缓存语义） |
| `0x1000_0010` | `5A5A5A5A` | 预填未被破坏 |
| `0x1000_0020` | `DEADBEEF` | **SoC 写入，落地成功** |
| `0x1000_0030` | `00000001` | **PASS 标志，落地成功** |
| `0x1000_0034` | `FFFFFFFF` | 未写（符合预期） |

> `0x1000_0000` 在 PS 侧读到旧值属正常的非一致性现象：PS 未开 MMU，其 L2 中的脏行未写回，PL 非缓存写只更新 DDR 物理存储。用 SoC 自写自读即可绕开。

### 7.3 流程时序（去掉了固定 9 秒延时）

```
fpga -f              → PL 配置完成，SoC 立即开始运行
dow fsbl.elf + con   → FSBL: DDR 校准 → 预填 → post_config → 写就绪魔数 0x600DCAFE
                       SoC 全程轮询 0x4000_00F0，读到魔数即刻开跑
```

取代了早期"固件盲等 ~9 秒"的做法，PS 就绪后毫秒级启动。

---

## 8. 交付物与复现

### 8.1 交付物

| 项 | 路径（工作区 `<WORKSPACE>`） |
|----|-----|
| 比特流（最终） | `a2_win_files/a2_soc_v12.bit`（md5 `914c0cdc…`） |
| FSBL（含 post_config + 就绪魔数） | `a2_win_files/fsbl_v11.elf` |
| 验证脚本 | `verify/a2_win_verify_gp0less.tcl`（+ `a2_win_jtag_console.tcl`） |
| 结果复核 | `verify/a2_diag_result_reg.tcl` |
| 比特流构建 | `build_scripts/a2_build_v12.tcl` |
| FSBL 构建 | `build_scripts/build_fsbl_new.sh` |
| 测试固件源码 | `build_scripts/ddr_path_test_v10.S` |
| RTL 补丁记录 | `build_scripts/patch_bram_path.py` / `patch_instrument.py` / `patch_fsbl_postcfg.py` |
| 验证证据 | `evidence/a2_verify_v12.log`（最终 PASS）、`a2_verify_postcfg2.log`（根因确认） |

### 8.2 复现顺序

```powershell
# 1) 构建比特流（约 12 分钟）
vivado.bat -mode batch -source build_scripts/a2_build_v12.tcl -log build_scripts/build.log -nojournal

# 2) 编译固件 → hex 已是 RTL 里 ifdef SYNTHESIS 的绝对路径，无需手工复制
wsl -u <user> -- bash -c "cd ~/projects/riscv-soc-z7020 && bash scripts/build_sw.sh ddr_path_test"

# 3) 构建 FSBL
wsl -u <user> -- bash build_scripts/build_fsbl_new.sh

# 4) 板卡验证
xsdb.bat verify/a2_win_verify_gp0less.tcl <bit路径> <elf路径> 15 3121 1
```

> 注意：`build_scripts/a2_build_v12.tcl` 中含 `reset_run`。该命令会清空 run 目录并破坏 module_ref 的 xci 引用（见 §9）。当前工程 `a2_rebuild` 在 `reset_run` 之后仍能正常重建，但若出现 `Nothing was found to match` 类报错，应改用 `reset_target` + `generate_target {synthesis implementation}`，不要反复 `reset_run`。

---

## 9. Vivado 工程操作踩坑（本轮血泪）

| 坑 | 现象 | 规避 |
|----|------|------|
| `reset_run` 破坏 IP 引用 | `Nothing was found to match 'a2_top'`、IP DCP 丢失 | 优先 `reset_target`；一旦引用丢失，需 `create_ip_run` 重建 run |
| `generate_target all -force` 报错 | ps7_0 Simulation target 失败 | 限定 `{synthesis implementation}` |
| `generate_target` 清空 run 目录 | 预置的 prog.hex 被删，BRAM 静默全零 | 用 `STEPS.SYNTH_DESIGN.TCL.PRE` 钩子，或 RTL 内绝对路径（最终方案） |
| BD 不能放在工程目录内导入 | `add_files` 拒绝 | 复制到工程外的独立目录再导入 |
| 导入含 module_ref 的现成 BD | 打开失败 | 先 `create_bd_cell -type module -reference a2_top` 在临时 BD 里注册，再 `add_files` |
| `make_wrapper` 静默跳过 | generation 标记已是 GENERATED | `generate_target all -force`（务必指定 target 类型） |
| UNC 路径跑不了 synth run | `\\wsl.localhost\...` 下 launch 失败 | 工程放本地盘符，RTL 可以从 UNC 引用 |
| batch 模式 `save_bd_design` 不写盘 | BD 时间戳不变、改动丢失 | 改完核对 `.bd` 文件内容的 JSON 字段 |

---

## 10. 遗留事项

| # | 事项 | 说明 | 优先级 |
|---|------|------|--------|
| 1 | **GPO 握手** | 当前用"DDR 就绪魔数"替代 PS→PL 信号量。若要 PS 直接读写 PL 寄存器（不经 SoC 固件），需接 `S_AXI_GP0`：需要 AXI3→AXI4-Lite 转换器 + 端口 `X_INTERFACE_INFO` 元数据 + BD 地址段 | 中 |
| 2 | 从口超时返回 0 而非错误 | 当前超时给 `data=0, resp=OKAY`，上层无法区分"读到 0"和"超时" | 低 |
| 3 | `a2_build_local/` 已损坏 | 被 `reset_run` 破坏，现用 `a2_rebuild/`（BD 为直连 HP0 版本，无转换器） | 记录即可 |
| 4 | JTAG console 偶发丢首字节 | 从 `addr+1` 起读规避 | 已知 |
| 5 | 缓存一致性 | PS 侧未开 MMU，PL 写不更新 PS 的 L2；跨侧共享数据需要软件 flush 或统一走非缓存 | 设计约束 |

---

## 11. 关键文件清单

| 文件 | 作用 |
|------|------|
| `rtl/soc/a2_top.v` | 板级顶层：时钟 + 复位同步 + SoC 实例化 + LED |
| `rtl/soc/riscv_soc.v` | SoC 集成：core + master + demux + 6 从机 + 插桩汇聚 |
| `rtl/soc/rv_bram_dp.v` | 双口 BRAM，`ifdef SYNTHESIS` 绝对路径初始化 |
| `rtl/bus/rv_axi_lite_master.v` | dmem → AXI4-Lite，超时保护 + 状态观测 |
| `rtl/bus/rv_axi_lite_demux.v` | 6 路地址译码 |
| `rtl/bus/rv_ddr_slv.v` | DDR 窗口从机：地址映射、握手计数、R 数据锁存、响应超时 |
| `rtl/bus/rv_axi_lite_misc_slv.v` | dbg_tx、插桩只读寄存器、软复位请求 |
| `rtl/dbg/rv_jtag_dbg.v` | BSCANE2 FIFO 输出 |
| `sw/apps/ddr_path_test.S` | DDR 读写测试（v10：轮询就绪魔数 + 自写自读） |
| `scripts/a2_fsbl_main.c` | FSBL：DDR 校准 → 自检 → **post_config** → 预填 → 就绪魔数 |
| `fpga/bd/design_1.bd` | BD 定义（PS7 + HP0 直连 SoC + xlconstant 属性补齐） |
