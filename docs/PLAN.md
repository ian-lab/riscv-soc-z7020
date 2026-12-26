# RISC-V SoC 项目计划（MicroZus-20 / XC7Z020）

## 当前状态摘要（2026-12-06）

一个从零实现的 RV32IM SoC，已在真实板卡上跑通：综合、实现、烧写、外设、C 运行时、
CoreMark 全部完成并实测。

| 维度 | 结果 |
|---|---|
| 目标 | XC7Z020-2CLG400I（MicroZus-20），纯 PL 独立运行，50 MHz |
| 核 | RV32IM 五级流水，单发射，无 I$/D$，5 个外设经 AXI4-Lite 互连 |
| 资源 | LUT 3252（6.1%）、FF 2864（2.7%）、RAMB36E1 16、DSP48E1 12 |
| 时序 | 50 MHz 下 WNS +3.0~+4.3 ns；实测逻辑上限 **≈70~75 MHz** |
| **CoreMark** | 板上 **62.36 iter/s = 1.247 CoreMark/MHz**，CRC 与主机参考逐位一致 |
| **IPC** | 计时窗口 **0.359（CPI 2.78）**，其中 64% 周期是访存停顿 |
| 调试通路 | usbipd + xsct 烧写（`flash_board.sh` 自带 Adept 门禁与重试）；printf **同时**送硬件 UART（JM1，零误码）与自研 JTAG 逻辑串口（无外设兜底） |

下一步的优先级：**先修 IPC（数据通路），再提频率（加 MMCM）**，理由见文末「遗留问题」。

## 板卡事实（已从官方文档核实）

来源：`E:\mrco_zus\MicroZus_02_20171031`（用户手册 Rev1.0、原理图 20170910、
官方 Demo 工程），提取文本见 `docs/ref/`。

| 项 | 值 | 依据 |
|---|---|---|
| 板卡型号 | MicroZus-20 | 手册 1.x |
| FPGA | **XC7Z020-2CLG400I**，85k LC | 官方工程 `pl_led_stream_7020.xpr` → `Part=xc7z020clg400-2` |
| 器件丝印（实机照片） | `XILINX / ZYNQ / XC7Z020 / CLG400ABX1701 / D5346048A / TAIWAN / 21- / TMR407.80-UG` | 2026-12-06 实物拍照 |

> **速度等级备注**：丝印已确认 **XC7Z020 + CLG400** 封装、2021 年产。
> 但速度等级位（`CLG400` 前紧贴的 `1`/`2`）在照片中被裁掉，尚未定案
> （工程文件写 `-2`，用户手册写 `-1`）。
> 该疑点**已不影响任何环节**：按 `-2` 综合的比特流已在这颗芯片上实测跑通
> （`hello` 全过、CoreMark 700 次迭代），50 MHz 下 WNS 最差 +2.6 ns，余量 13%。
> Xilinx 对速度等级不一致只报 CRITICAL WARNING，不拒绝烧写。
| 封装 | CLG400 | 同上 |
| PL 时钟 | **K17，50 MHz**，3.3V 有源晶振 | 手册表 2-3 |
| PS 时钟 | E7，33.333 MHz | 手册表 2-3 |
| PL 复位 | **E17**（K7 按键，按下拉低，同时复位 PS） | 手册表 2-4 |
| PL LED | D8~D11：**M15 / G14 / M17 / G15**，**低电平点亮**（实测，见下） | 手册 2.6.2 + 官方 XDC + 实测 |
| PL 按键 | K1~K4：**M19 / M20 / L16 / F16**，上拉、按下为低 | 手册表 2-5 |
| USB-JTAG | 板载，FTDI **FT232HL**，J19 Micro-USB | 原理图 JTAG 页 |
| USB-UART | CP2102 → **PS_MIO48/49（PS UART1）** | 原理图 Page08 |
| 存储 | 512MB DDR3（PS 侧）、128Mbit QSPI | 手册 1.x |
| 启动模式 | SW4 拨码：On/On=JTAG，On/Off=QSPI，Off/Off=SD（出厂默认） | 手册表 2-2 |
| 扩展口 | JM1/JM2 各 40pin，共 72 个 PL GPIO，默认 3.3V | 手册 2.6.3 |

约束文件：`fpga/constrs/microzus_20.xdc`。

## 关键约束与已定决策

| 项 | 决定 |
|---|---|
| 目标器件 | `xc7z020clg400-2`（Vivado 2018.3 已验证支持） |
| 系统形态 | 纯 PL 独立运行，PS 不参与 |
| 时序目标 | **50 MHz 直接由 K17 驱动，不用 MMCM**（后续如需提速再加） |
| 控制台 | **硬件 UART**（CH340 接 JM1，115200 8N1，零误码）为首选；`printf` 同时镜像到 JTAG 逻辑串口（BSCANE2/USER1）作无外设兜底。接线见 `docs/jm1_uart_wiring.md` |

## 地址映射（规划）

| 区间 | 设备 | 说明 |
|---|---|---|
| `0x0000_0000 - 0x0000_FFFF` | BRAM 64 KB | 端口 A 取指，端口 B 数据 |
| `0x1000_0000` | UART0 | 16550 风格，115200 8N1 |
| `0x1000_1000` | GPIO | LED / 按键 |
| `0x1000_2000` | CLINT | `mtime` @ +0x00，`mtimecmp` @ +0x08 |
| `0xF000_0000` | 仿真专用 | 测试结果魔数口（仅 TB） |
| `0xF000_0008` | 性能剖析 | 写 1/0 开关 IPC 统计窗口（`coremark_ipc.sh`） |
| `0xF000_0010` | JTAG 调试口 | 写字节流入 BSCANE2/USER1 的 1 KB 缓冲，供 `jtag_console.sh` 回读 |

## P6 进展（实机：JTAG 通路已打通）

### 频率上限实测（频率扫描）

`fpga/tcl/impl.tcl` 支持用环境变量 `CLK_PERIOD` 覆盖时钟约束，
`fpga/scripts/vivado_fmax.sh <ns>` 做单点扫描。结果：

| 目标周期 | 频率 | WNS | 最差路径延迟 | 结论 |
|---|---|---|---|---|
| 20 ns | 50 MHz | +3.0 ~ +4.3 | ~16 ns | 收敛 |
| 15 ns | 66.7 MHz | **+0.715** | 14.18 ns | 收敛 |
| 13 ns | 76.9 MHz | **-0.283** | 13.30 ns | **不收敛** |

**结论：本设计逻辑上限约 70~75 MHz**（按实测路径 13.3 ns 推算 ≈ 75 MHz），
比当前 50 MHz 还有约 1.5 倍空间。

关键路径两条（都终止于 `me_result`，即 EX 级结果寄存器）：

- `dx_instr[18] → me_result[29]`：指令字段 → ALU 控制 → ALU → 结果（14.18 ns）
- `wb_rdata[31] → me_result[29]`：写回数据 → 前递选择 → ALU → 结果（13.30 ns）

即瓶颈是 **EX 级的「前递 mux + ALU」串在一拍内**。

**要用上这个余量必须先加 MMCM**：板载 K17 是 50 MHz 固定晶振，当前设计直接用
它做时钟；要跑 70 MHz 以上得用 MMCME2 倍频输出（Zynq 的 MMCM 输出能力远高于此，
瓶颈在逻辑不在 PLL）。

**再往上提的改法**（按性价比）：把前递/操作数选择从 EX 挪到 ID 级预先选好，
让 EX 只做 ALU——可望再拿 2~3 ns；或把移位/乘法单独打一拍。

### 板上 CoreMark 实测（700 次迭代）

第一次在真实硅片上跑 CoreMark，`ITERATIONS=700`（满足官方「≥10 秒」规则）。

| 项 | 板上实测 | 仿真值 | 一致性 |
|---|---|---|---|
| Iterations | 700 | — | — |
| Total time | ≈ 11.22 s | 700×0.016036 = 11.225 s | ✓ |
| Total ticks | ≈ 561.2 M | 700×801804 = 561.26 M | ✓ |
| **Iterations/Sec** | **62.36** | 62.359379 | ✓ |
| **CoreMark/MHz @50 MHz** | **1.247** | 1.247 | ✓ |

结论：**板上性能与 RTL 仿真完全吻合**，1.247 CoreMark/MHz。

注意：JTAG 串口在长输出（573 字节）上约有 1/3 的字符被替换，所以**不能靠直接念
打印出来的数字**，上面这些数值是按「迭代数 / 总时间 / ticks 三者互算」交叉验证的，
并且与仿真逐项对上。（该限制已于 2026-12-08 用硬件 UART 复核消除，见下节。）

#### 硬件串口复核（2026-12-08）

USB-TTL（CH340）接到 JM1 后，同一比特流（`out/coremark.bit`，`ITERATIONS=700`，
RTL 自 12-06 后未改动）经**硬件 UART** 重跑，输出零误码，573 字节完整取回：

```
2K performance run parameters for coremark.
CoreMark Size    : 666
Total ticks      : 561248965
Total time (secs): 11.224979
Iterations/Sec   : 62.360916
Iterations       : 700
Compiler version : GCC 15.2.0
Compiler flags   : -O2 -march=rv32im_zicsr -mabi=ilp32
Memory location  : STATIC
seedcrc          : 0xe9f5
[0]crclist       : 0xe714
[0]crcmatrix     : 0x1fd7
[0]crcstate      : 0x8e3a
[0]crcfinal      : 0x65c5
Correct operation validated. See README.md for run and reporting rules.
CoreMark 1.0 : 62.360916 / GCC 15.2.0 -O2 -march=rv32im_zicsr -mabi=ilp32 / STATIC
```

| 项 | 硬件 UART 实测 | JTAG 串口实测 | 仿真值 |
|---|---|---|---|
| Total ticks | 561,248,965 | ≈ 561.2 M | 561.26 M |
| Total time | 11.224979 s | ≈ 11.22 s | 11.225 s |
| Iterations/Sec | 62.360916 | 62.36 | 62.359379 |
| CoreMark/MHz @50 MHz | 1.247 | 1.247 | 1.247 |

两项改进：

1. **数据可信度提升**。三路 CRC（`0xe714` / `0x1fd7` / `0x8e3a`）与分数出现在**同一帧完整输出**中，
   不再需要靠「迭代数 / 总时间 / ticks」互算做交叉验证；`Correct operation validated`
   由 CoreMark 自身打印。
2. **可复现**。流程固化为 `flash_board.ps1 -BitFile <bit> -Verify`，一条命令完成
   烧写 + 串口取回，见 `docs/jtag_flashing.md`。

结论不变：**62.36 iter/s = 1.247 CoreMark/MHz @ 50 MHz**，CRC 与官方 2K performance run 逐位一致。

### 无串口时的打印方案：JTAG 逻辑串口（保留作兜底）

板卡没有可用串口时，`printf` 输出可以走现有 JTAG 线取出，**不需要任何额外硬件**。

**可行性依据**：`xsdb`（SDK 自带调试器）的 `jtag sequence` 支持任意
`irshift`/`drshift` 扫描并带 `-capture`，实测用它 `drshift` 32 位可正确读回
`IDCODE 0x23727093`。因此可以在 PL 里挂一个 `BSCANE2`（USER1）当作 JTAG 寄存器。

**实现**（`rtl/dbg/rv_jtag_dbg.v`）：

- `uart_putc` 在写 UART 的同时写 `0xF000_0010`，该地址由 misc 从机识别并产生
  单拍写脉冲；
- 512 字节缓冲，clk 域写；JTAG 侧按**绝对地址**取字节，host 自己带地址读，
  **不做任何「谁消费了这个字节」的跨时钟握手**；
- DR 32 位布局：`[31] valid / [30:21] wr_ptr / [20:13] data`。

**为什么不握手**：早期版本用「capture 时弹栈推进读指针」，上板实测
**FPGA 弹了 194 个字节、host 只收到 172 个**。原因是 hw_server 偶发对同一轮扫描
重试，一次扫描出现两次 capture，第一次取走的字节被覆盖。改成 host 带地址读之后，
重试变成幂等操作，失步问题消失（实测 `READ_BYTES == WPTR`）。

**当前保真度**：单次 ~193 字节的输出中约有 5~6 个字符被替换（多为误读成 `0x0A`），
其余全部正确。残余问题在「JTAG 时钟域采样 clk 域寄存器」这一步，属于跨时钟取样
的边界行为。要彻底干净，有两条路：把读通路改成单时钟域＋显式异步 FIFO，
或者直接接一根 USB-TTL 到 JM1（推荐，成本最低且彻底）。

**用法**：

```bash
bash fpga/scripts/jtag_console.sh 15 out/hello.bit   # 烧写并取输出
bash fpga/scripts/jtag_console.sh 15                # 只取（板子已在跑，可按 K7 复位重跑）
```

实测 564~826 次扫描/秒（约 1.2~1.8 ms 一次），对几百字节的输出来说足够。

### 板上实测：LED 是「低电平点亮」（与厂商文档相反）

手册 2.6.2 与厂商 demo 源码注释都写 `1 - on`（高电平点亮），**但实测是反的**：

`bringup` 校准阶段向 `GPIO_LED` 依次写 `0xF / 0x0 / 1<<i`，观察到的现象是
写 `0xF` 四颗**全灭**、写 `0x0` 四颗**全亮**、写 `1<<i` 时**对应那颗灭**其余亮。
即 **FPGA 引脚为高 → 灯灭**。

原理图（MicroZUS 20170910）上四路是 **PNP** 接法：发射极接 LED 阴极、集电极接地、
基极由 Bank35 引脚驱动，基极被拉**低**才导通点亮。这与实测一致，说明手册/demo
的注释是错的。

处理方式：电气反相只放在板级顶层 `rtl/soc/fpga_top.v` 一处
（`assign led = ~led_soc;`），SoC 内部与软件侧保持「1 = 点亮」的直觉语义。

顺带一个有价值的副作用：这次观察**同时证明了核心执行完全正确**——程序写
`0xF → 0x0 → 1<<0 … 1<<3`，LED 就严格按反相关系逐步变化，位序也对得上。

### 板级自检程序 `sw/apps/bringup.c`

无串口条件下全靠 LED 表达结果，循环两个阶段：

1. **校准**：全亮 0.6 s → 全灭 0.3 s → 依次只亮 `led[0..3]`（各 0.5 s，间隔 0.3 s）
   —— 一次性确定丝印位置与 bit 的对应关系，并验证 4 路 LED 都好。
2. **结果**：通过 = `0xA`（bit1+bit3）闪 3 次；失败 = 只闪 `bit(err-1)`，
   `err` 即失败用例号（1=GPIO 读回，2=RAM 读写与字节选通，3=ALU/M/D，4=定时器中断）。


### USB 直通链路

板载 USB-JTAG 在 Windows 侧枚举为 `USB\VID_0403&PID_6014`，`BusReportedDeviceDesc`
报 **"Digilent USB Device"**——FT232HL 跑的是 **Digilent（JTAG-HS2 兼容）固件**，
不是通用 FTDI MPSSE，因此 Vivado 的 Digilent 驱动可直接识别。

链路：Windows `usbipd-win 5.3.0`（`bind` + `attach --wsl`）→ WSL 内核 `vhci-hcd`
→ `/dev/bus/usb/001/002`。注意两个坑：

- `usbipd bind` 需要管理员；`usbipd.exe` 装完不在已打开终端的 PATH 里，要用全路径。
- vhci 建出的设备节点默认 `crw------- root root`，非 root 的 Vivado 打不开，
  需要一条 udev 规则（`scripts/usb_perm.sh`，一次性 sudo）。
- **AlmaLinux 8 全部仓库（含 EPEL）都没有 `usbip` 客户端**，已从内核
  `tools/usb/usbip` 自行编译到 `~<USBIP_ROOT>`（免 root）备用；实际上
  usbipd 5.3 自带静态 `usbip`，`attach --wsl` 直接可用。

### JTAG 链实测

```
Digilent JTAG-HS2 201706300081
  1  arm_dap   idcode 4ba00477  irlen 4
  2  xc7z020   idcode 23727093  irlen 6  fpga
```

- **IDCODE `0x23727093` 确认为 XC7Z020**。注意 IDCODE **不含速度等级**，
  所以 `-1` / `-2` 的疑点无法靠它定案，只能看芯片丝印。
- PS 侧两个 Cortex-A9 显示 `Running`，说明板子按出厂默认从 SD 卡启动了。

### 烧写入口：xsct，而不是 Vivado 批处理

**Vivado 2018.3 的 `-mode batch` 里没有 Hardware Manager 的 Tcl 命令**
（`open_hw_manager` 报 `invalid command name`，实际只有
`apply_hw_ila_trigger` / `write_hwdef` / `write_hwx` 三个 `*hw*` 命令）。

改用 **SDK 自带的 `xsct`**，走 `hw_server` → Digilent 电缆：

```bash
bash fpga/scripts/xsct_program.sh out/riscv_soc.bit
```

流程：`connect` → `targets`（必须先枚举，否则电缆显示 closed）→
`targets -set -filter {name =~ "*APU*"}` → `fpga -f <bit>`。实测 3.9 MB 比特流
约 3 秒写完，返回 `PROGRAM_RESULT: OK`。

另外 XSCT 里没有 `current` 命令，要看当前目标就用不带参数的 `targets`。

## P5 进展（BRAM 预载 + 完整实现）

### BRAM 初始化

`rv_bram_dp` 里直接 `initial $readmemh("prog.hex", mem);`，文件名相对工作目录。
构建脚本把当前程序拷成 `prog.hex`，仿真（`sim/build/prog.hex`）与综合（`/tmp/prog.hex`）
共用同一条路径，不再依赖 testbench 灌入。

**验证**：综合后读取 16 个 RAMB36E1 的 `INIT_00` 属性，换成另一个程序（
`hello` → `test_basic`）后 **15/16 个单元的值随之改变**，证明程序内容确实写进了
BRAM 初始化属性，比特流上电即带程序。

### 板级顶层

`rtl/soc/fpga_top.v`：只暴露板卡真实信号（clk/rst_n/led/key/uart），
仿真专用端口（sim_exit/code/fail_id）在此悬空，避免"未约束 IO"报错；
`rst_n` 经两级同步后使用（异步置位、同步释放）。

### 实现结果（xc7z020clg400-2，50 MHz）

| 指标 | 数值 |
|---|---|
| WNS / TNS | **+3.682 ns / 0.000**（无失败端点） |
| WHS / THS | +0.100 ns / 0.000 |
| Slice LUTs | 3252（6.11%） |
| Slice Registers | 2864（2.69%） |
| Block RAM | 16 × RAMB36E1（11.43%） |
| DSP48E1 | 12（5.45%） |
| 比特流 | `out/riscv_soc.bit`，3.9 MB |

按 WNS 估算最高频率约 `1/(20-3.682) ≈ 61 MHz`，50 MHz 下余量 23%。

## 阶段与状态

| 阶段 | 内容 | 通过判据 | 状态 |
|---|---|---|---|
| P0 | 工具链、骨架、Vivado 批处理冒烟 | `get_parts` 返回器件；Vivado batch 可跑 | ✅ |
| P1 | RV32IM 五级流水 + 定向自检 | 13 组用例全过 | ✅ |
| P2 | IMEM/DMEM 桥、AXI4-Lite 互连、地址译码 | 协议断言通过，无 X 传播 | ✅ |
| P3 | UART / CLINT / GPIO | 回环正确，mtime 中断可触发 | ✅ |
| P4 | 启动代码、printf、ELF→hex | SoC 级仿真打印 `hello riscv` | ✅ |
| P5 | 综合实现、50 MHz 时序、资源报告 | WNS > 0 | ✅ |
| P5b | CoreMark 移植（官方源码 + 本地移植层） | 四路 CRC 与主机参考实现逐位一致 | ✅ |
| P6a | USB 直通 + JTAG 链 + 烧写 | 能烧比特流并运行 | ✅ |
| P6b | 板级自检（LED 校准 + 4 个功能用例） | 无串口也能判 PASS/FAIL | ✅ |
| P6c | 板上 CoreMark 正式跑分 | 700 次迭代，与仿真一致 | ✅ |
| P6d | 串口控制台（硬件 UART） | CH340 接 JM1，115200 8N1 收发正常；`uart_test` 心跳与 CoreMark 长输出零误码 | ✅ |
| P6e | 烧写流程固化 | `flash_board.sh` 自带 Adept 健康门禁 + 单会话扫描烧写 + 重试 | ✅ |
| P7 | 性能优化：数据通路/IPC、MMCM 提频 | CoreMark 提升可量化 | 待做 |
| P8a | 最小抢占式内核（轮转调度 + 1 ms tick + 完整上下文切换） | 4 任务仿真 PASS，3 tick 内完成轮转；text 11.7 KB + bss 8.1 KB | ✅ |
| P8b | int8 量化 CNN（MNIST）系统集成 | 板卡 10/10 正确；4,706,769 cycles/张 = 94.1 ms @50 MHz；argmax 与参考 10/10 一致，logits 偏差 ≤1 | ✅ |
| P8 | 功能扩展：C 扩展、PLIC、DDR3、I-Cache、RT-Thread | 逐项增量 | 待做 |

> P8a 详见 `docs/mini_kernel.md`：以 `mscratch` + 完整上下文帧实现抢占调度，
> 入口为 `sw/kernel/`。shell 任务为实验性（UART 轮询与 CLINT 的 AXI 写竞争），
> 稳定 demo 不含 shell；正式启用 shell 需先做 PLIC + UART 接收中断。
>
> P8b 详见 `docs/cnn_mnist_fpga.md`：conv1-avgpool-conv2-avgpool-FC 两层 CNN，
> 纯 numpy 训练 + 2 的幂 scale int8 量化（无浮点），权重 9,064 B 全部预置于 BRAM。
> 板卡实测 10/10 正确、94.1 ms/张；瓶颈是 AXI4-Lite 访存停顿（CPI 2.78），
> 后续优化按「数据侧双端口 BRAM → 循环展开 → MAC 自定义指令 → DSP48 阵列」排序。

## 微架构要点

- 取指：BRAM 输出寄存，固定 1 拍延迟；**2 深度指令队列**按发出地址打标签，
  解决「冻结时地址不变、BRAM 读出刷新导致地址与数据错位」。
- 数据：`req` 脉冲 + `ack` 完成握手，经 `rv_axi_lite_master` 转成 AXI4-Lite；
  主桥不做 outstanding、不流水，一次一笔，与顺序单核匹配。
- 互连：`rv_axi_lite_demux` 为 1 主 5 从解复用，`aw_sel/ar_sel` 独热由 SoC 顶层
  按地址译码给出（4 KB 粒度）。主机在整笔事务期间保持地址，选择向量天然稳定。
- 冲突：load-use 只冻结前端并在 ID/EX 插气泡，后端继续推进（避免死锁）。
- 前递：EX/MEM 提供**写回值**（`ex_wb_value`）而非访存地址；load 除外；
  MEM/WB 提供最终写回值。CSR 与 JAL 的 `pc+4` 必须走写回值通路。
- 除法：33 周期恢复余数法，`busy/done` 冻结 EX。
- 乘法：`$signed` 与 `$unsigned` 混用会使整个表达式退化为无符号，
  MULHSU 必须显式做符号/零扩展到 64 位。

## P2 验收结果（Vivado 2018.3 综合冒烟）

| 指标 | 数值 | 说明 |
|---|---|---|
| Slice LUTs | 2861 (5.38%) | 含核、主桥、解复用、两个从机 |
| Slice Registers | 2556 (2.40%) | |
| Block RAM | **16 × RAMB36E1** (11.4%) | 64 KB 真双端口，方向正确 |
| DSP48E1 | 12 (5.45%) | 三个 32×32→64 乘法变体各 4 个 |
| 综合状态 | 0 error，0 critical warning，15 s | `-mode out_of_context` |

仿真：`test_basic` 在 SoC 级 PASS（575 周期，6 写 / 7 读），
`test_axierr` 验证未映射地址返回 DECERR 且总线不挂死（46 周期）。
AXI4-Lite 协议断言（VALID 保持、地址/数据稳定、响应不多于请求、无 X）全部静默通过。

后续可优化：三个乘法变体可合并为一次 33×33 有符号乘法，DSP 可由 12 降到 4。

## P3 验收结果

| 外设 | 寄存器 | 验证方式 |
|---|---|---|
| UART | `0x0` TX/RX，`0x4` 状态，`0x8` 控制，`0xC` 分频 | 115200 8N1，TB 侧比特级解码 |
| GPIO | `0x0` LED，`0x4` 按键 | 写读回校验 + 按键输入比对 |
| CLINT | `0x0/0x4` mtime，`0x8/0xC` mtimecmp | 机器定时器中断 → ISR 置内存标志 |

联调程序 `test_periph.S` 全流程通过（34964 周期）：
GPIO 写读回 → 打印 `HI\r\n` → 等待并回显 `K` → 定时器中断触发 → 打印 `OK\r\n` → 通过。
串口监视解出 8 字节 `HI..KOK.`（`\r\n` 显示为点），与程序行为一致。

综合（含全部外设）：0 error / 0 critical warning，
LUT 3271（6.15%）、FF 2959（2.78%）、RAMB36E1 16、DSP48E1 12。

### P3 期间修正的三个实际缺陷

1. `rv_axi_lite_csr_slv` 漏了 `rdata <- rd_data` 连线，所有外设读回值悬空——
   GPIO 读回校验因此失效，串口忙标志永远读到 0。
2. UART 的 `tx_busy` 在停止位**起始**就清零，软件立刻发下一字节把停止位压没，
   接收方对后续字节全部错帧。修正为停止位走完一个完整位时间才清忙标志。
3. 忙时写入被静默丢弃。改为 1 字节保持寄存器：忙时缓存、空闲自动发出。

## P4 验收结果（C 运行时）

软件栈：

```
sw/boot/crt0.S   设置 sp、清 .bss、安装 mtvec、call main；陷阱入口保存
                 caller-saved 寄存器后转 C 处理，返回新 mepc 再 mret
sw/lib/soc.h     寄存器映射 + CSR 内联辅助
sw/lib/uart.c    轮询收发
sw/lib/printf.c  %c %s %d %u %x %X %p %% 与零填充宽度
sw/lib/string.c  memcpy/memset/memmove/strlen（编译器隐式调用）
sw/lib/trap.c    陷阱分发、CLINT 辅助、soc_exit
sw/apps/hello.c  C 语言自检
```

`hello` 在 SoC 上跑通（838707 周期，串口输出 192 字节）：

```
=== RISC-V SoC on MicroZus-20 ===
build: Dec  6 2026 13:33:02
gpio: led=5 key=a
fmt : d=-12345 u=4000000000 x=deadbeef X=07 c=R s=riscv
timer: fired after 5318 cycles
post-irq: led=5
ALL PASS
```

数值格式、负数、无符号大数、零填充宽度、字符/字符串全部正确；
定时器中断在 5318 个周期后触发，中断返回后上下文完好。

综合（含 C 应用）：LUT 3268（6.14%）、FF 2959（2.78%），0 error / 0 critical warning。

### P4 期间发现的核心 bug（严重）

**分支/JAL 在后端停顿时会丢掉自己的写回。**
若 JAL 在 EX 级判定跳转时，后面的 MEM 级正好在等 store 的 ack（`stall_me=1`），
此时的 `flush` 会把 ID/EX 一起清掉，JAL 既没进 EX/MEM 也没写回 `ra`；
但 PC 已经重定向了 —— 表现为"函数被调用但返回地址是上一个函数的"。
编译型代码里 `store 若干 → call` 极其常见，所以这个问题直到跑 C 程序才暴露。

正确做法（两段处理）：
- `stall_me` 时保持 ID/EX 不动，让分支/JAL 留在 EX 等待继续下传；
- 非停顿时分支/JAL 已在同拍进入 EX/MEM，此时必须把 ID/EX 置为气泡，
  否则其后顺延的指令会跟着执行（曾因此让 crt0 的清 .bss 循环死循环）。

## P5b 验收结果（CoreMark）

官方源码（`sw/coremark/`，Apache-2.0，与 eembc/coremark 主分支一致）+ 本地移植层
（`core_portme.[ch]`）。配置为官方 **2K performance run**：`TOTAL_DATA_SIZE=2000`
（每算法 666 字节）、`MEM_STATIC`、`SEED_VOLATILE`、`MULTITHREAD=1`。

| 项 | 值 |
|---|---|
| 计时源 | CLINT `mtime`，1 tick = 1 周期，50 MHz |
| 代码/数据 | text 24.1 KB，data 24 B，bss 2.0 KB（64 KB BRAM 内） |
| 1 次迭代 | 801,804 tick（0.016036 s），**62.36 iter/s，1.247 CoreMark/MHz** |
| 3 次迭代 | 2,405,320 tick（0.048106 s），62.36 iter/s，同上 |

CRC 与 **x86 GCC 参考实现逐位一致**（同一 `core_*.c`、同配置、同迭代次数）：

| 迭代次数 | crclist | crcmatrix | crcstate | crcfinal | 主机参考 crcfinal |
|---|---|---|---|---|---|
| 1 | 0xe714 | 0x1fd7 | 0x8e3a | 0xe714 | 0xe714 ✓ |
| 3 | 0xe714 | 0x1fd7 | 0x8e3a | **0x2e87** | 0x2e87 ✓ |

前三个 CRC 本身就是官方 2K performance run 的已知值（`list_known_crc[3]` 等），
`crcfinal` 则随迭代次数变化，因此额外用主机参考实现做了两次交叉验证
——覆盖了跨迭代的 CRC 累加链，不是“打印对了”。

仿真里必然出现 `ERROR! Must execute for at least 10 secs` 与 `Errors detected`：
这是 CoreMark 的时长规则（同 x86 上跑 1 次迭代也会触发），不是计算错误。
上板时把迭代次数提到 **700**（≈11.2 s）即可满足该规则并给出正式分数。

跑法：`bash scripts/run_coremark.sh [迭代次数]`（自动校验 CRC 并换算 CoreMark/MHz）。

## 风险（现状更新）

- **R1（已解决，2026-12-08）** 板载 USB-UART（CP2102）接在 **PS MIO48/49**，纯 PL 无法驱动。
  已采用 **(A) 外置 USB-TTL 接 JM1**：`uart_tx=R19(JM1-9)`→模块 RXD、
  `uart_rx=T19(JM1-10)`→模块 TXD、`GND=JM1-12`，**VCC 不接**，115200 8N1。
  实测零误码，CoreMark 长输出 573 字节完整取回（见「硬件串口复核」节）；
  接线详图见 `docs/jm1_uart_wiring.md`。
  自研 JTAG 逻辑串口保留作无外设时的兜底；(B) PS 桥、(C) JTAG-to-AXI 两条路未采用。
- **R2（已解决）** WSL USB 直通已打通：usbipd-win 5.3 + `usbipd bind/attach --wsl`，
  设备识别为 `Digilent JTAG-HS2`。注意三坑：`bind` 需管理员、装完 PATH 未刷新、
  vhci 设备节点默认 `crw-------` 需 udev 规则（`scripts/usb_perm.sh`）。
  另有四个后续踩到的坑（`bind --force` 中断致设备闪断、Adept 初始化竞态、
  `xsdb` 的 rlwrap 层段错误、重启后 busid 变化），
  排障结论与固化流程见 `docs/jtag_flashing.md`。
- **R3（仍在）** Vivado 2018.3 对 SystemVerilog 支持有限：RTL 锁定 Verilog-2001。
- **R4（仍在）** WSL 内存 7 GB：实现阶段需限制 `-jobs`。
- **R5（新）** 速度等级未定案：丝印未拍到 `CLG400` 前的 `1`/`2`。当前按 `-2` 综合，
  实测可用，不阻塞。若是 `-1`，50 MHz 下余量仍充足，但频率上限会再低 10~15%。

## 遗留问题与下一步（按性价比排序）

### 1. 访存太慢 —— 最大的性能杠杆

实测：CoreMark 计时窗口内 288,201 条指令用了 801,819 周期（**IPC 0.359**），
其中 513,618 周期是停顿，按 68,876 次访存折合 **每次数据访问约 6~7 周期**。

现状：取指直连 BRAM（1 周期），**数据访问却走 AXI4-Lite**，且 `load` 采用
「整条流水线冻结」式停顿。

| 措施 | 预期 CoreMark/MHz | 工作量 |
|---|---|---|
| 数据通路直连 BRAM 端口 B（AXI 只留给 MMIO，含端口仲裁） | 1.25 → **~2.0** | 小 |
| 再加 1~2 KB 直接映射数据缓存（写通，MMIO 旁路） | → **~2.3** | 中 |
| load-use 只停相关指令（记分板）而非冻结全流水 | +10~20% | 中 |

### 2. 频率 —— 需要先加 MMCM

实测逻辑上限 **≈70~75 MHz**（13 ns 约束下 WNS −0.283，实测路径 13.30 ns）。
但板载 K17 是 50 MHz 固定晶振，当前设计直接用它，**不加 MMCM 就用不上这个余量**。
关键路径是 EX 级「前递 mux + ALU」串在一拍：
`dx_instr[18]→me_result[29]`、`wb_rdata[31]→me_result[29]`。

把前递/操作数选择下移到 ID 级预先选好，可再拿 2~3 ns（→ ~85 MHz）。

### 3. 其他已知但暂不处理的

- JTAG 逻辑串口长输出现约 1/3 字符误码，根因是 JTAG 时钟域与 50 MHz 域的多 bit 取样
  边界行为。根治需单时钟域 + 异步 FIFO + 格雷码指针；或直接用硬件串口。
  **现状**：硬件串口（CH340 接 JM1）已可用，CoreMark 等长输出改走 UART，零误码；
  JTAG 串口降级为「无外设时的兜底」，用它的长输出时仍需按互算法交叉验证。
- `coremark` 的 `Total ticks` 首位偶有失真——**这是 JTAG 串口的取样问题，不是核的问题**。
  经硬件 UART 复核得 `Total ticks = 561248965`（对应 11.224979 s，与 700×801804 吻合），
  可直接采信；仅在用 JTAG 串口取数时才需要「迭代数 / 总时间 / ticks 三者互算」。
- 除法器是 33 周期移位减法，CoreMark 里影响不大，暂不优化。

## 仿真与工具

```bash
# 仿真
bash scripts/run_sim.sh core                    # 核心定向测试
bash scripts/run_sim.sh soc APP=hello           # SoC 级跑 C 程序
bash scripts/regress.sh                         # 全量回归（5 套）

# 软件
bash scripts/build_sw.sh <app> [编译参数]        # 交叉编译裸机程序
bash scripts/run_coremark.sh 1                  # CoreMark 跑分 + CRC 校验
bash scripts/coremark_ipc.sh 1                  # CoreMark + IPC / 访存剖析

# FPGA
bash fpga/scripts/vivado_smoke.sh               # 器件/流程冒烟
bash fpga/scripts/vivado_synth.sh               # 仅综合
bash fpga/scripts/vivado_impl.sh <app> [参数]    # 综合+实现+比特流
bash fpga/scripts/vivado_fmax.sh 13             # 频率扫描（13 ns ≈ 76.9 MHz）

# 板上
bash fpga/scripts/xsct_program.sh out/hello.bit        # 烧写
bash fpga/scripts/jtag_console.sh 15 out/hello.bit     # 烧写并回读 printf
bash fpga/scripts/jtag_console.sh 15                   # 只回读（按 K7 复位可重跑）
bash fpga/scripts/xsdb_idcode.sh                       # 原始 JTAG 扫描读 IDCODE

# 板上（推荐：自带 Adept 健康门禁与重试，见 docs/jtag_flashing.md）
bash fpga/scripts/flash_board.sh out/coremark.bit      # root 运行；配合硬件串口读结果

# 板上跑分（Windows 侧，先起串口抓取再烧写，自动校验 CRC）
# $TOOLS = "\<PROJECT_ROOT>\tools\win"
# powershell -ExecutionPolicy Bypass -File "$TOOLS\run_coremark_board.ps1"
```

`scripts/diag/`、`fpga/*/diag/` 存放排障时用过的一次性探测脚本，仅作记录。

工具链：`$HOME/toolchains/xpack-riscv-none-elf-gcc-15.2.0-1/bin`
编译必须用 `-march=rv32im_zicsr`（GCC 13+ 起 CSR 指令不再隐含在 rv32i 中）。
Vivado/SDK 2018.3；烧写走 SDK 的 `xsct`（Vivado 批处理没有 Hardware Manager Tcl 命令）。
