# MicroZus XC7Z020 烧写与跑分工具集（Windows 侧）

> **遗留状态（2026-12-13 标注）**：本目录为 A2 时代（usbipd + WSL 直通）工具，串口默认
> **<COM_PORT>**。现行板卡实践：串口 **<COM_PORT>**、Windows 原生 xsdb.bat + hw_server:3121、工作区
> `scripts\auto_accept.cmd` 一键验收。本套脚本保留作排障参考，新验收流程以工作区为准。

用于把比特流烧进板子、并通过硬件串口取回运行结果的一组建模脚本。
核心难点（usbipd 状态机、Adept 初始化竞态、xsdb 段错误）已封装在脚本内部，
正常使用只需一条命令。

本目录属工程仓库（受版本控制），可随 `git clone` 一起拿到。

- 排障原理与全部坑点：`docs/jtag_flashing.md`
- 串口接线：`docs/jm1_uart_wiring.md`

---

## 0. 路径约定

本文档位于 **WSL 文件系统**内，Windows 侧通过 UNC 访问：

```powershell
# 建议每次会话开始时先设这个变量
$TOOLS = "\<PROJECT_ROOT>\tools\win"
```

对应 WSL 路径：`$HOME/projects/riscv-soc-z7020/tools/win`

> 若 PowerShell 报 "UNC paths are not supported"，先
> `net use Z: \\wsl.localhost\AlmaLinux-8` 映射盘符，再从 `Z:\...` 运行。

---

## 1. 前置条件

| 项目 | 要求 |
|---|---|
| USB 直通 | `usbipd-win 5.3`（`C:\Program Files\usbipd-win\usbipd.exe`） |
| WSL | 发行版 `AlmaLinux-8`，已启用 `systemd` |
| Xilinx 工具 | `$HOME/Xilinx/SDK/2018.3`（烧写与串口） |
| JTAG 线 | 插板子 **J19**，系统识别为 `0403:6014` |
| 串口 | CH340 USB-TTL 接 **JM1**：`R19(JM1-9)→RXD`、`GND→JM1-12`，**VCC 不接**，115200 8N1 |

首次使用需管理员执行一次绑定（之后重启也保留）：

```powershell
& 'C:\Program Files\usbipd-win\usbipd.exe' bind --busid <busid>
```

`bind` 需管理员权限；`attach` / `detach` 不需要。

---

## 2. 文件清单

### 本目录（`tools/win/`）

| 文件 | 用途 |
|---|---|
| `flash_board.ps1` | 主入口：烧写任意比特流（自动查 busid、按需复位 usbip、失败重试、可选串口验证） |
| `run_coremark_board.ps1` | 跑分专用：先起串口后台抓取 → 再烧写 → 自动解析并校验 CRC |
| `run_kernel_board.ps1` | 内核板卡专用：先抓串口 → 烧写 → 解析调度统计并校验 tick/switches |
| `read_serial.ps1` | 单独读串口（自动识别 CH340 端口） |
| `capture_com4.ps1` | 字节级串口抓取（`Read(buf,0,n)` 累积，避免 `ReadLine` 超时丢数据） |
| `README.md` | 本文档 |

### WSL 侧核心脚本

| 文件 | 用途 |
|---|---|
| `fpga/scripts/flash_board.sh` | 清理 → 起 hw_server → Adept 健康门禁 → 单会话扫描 + 烧写 |

`run_coremark_board.ps1` 按 `$PSScriptRoot` 自动定位同目录的 `flash_board.ps1`，
因此整个 `tools/win/` 可以随意搬动或映射盘符。

---

## 3. 快速开始

### 3.1 烧一个比特流并看串口

```powershell
$TOOLS = "\<PROJECT_ROOT>\tools\win"

powershell -ExecutionPolicy Bypass -File "$TOOLS\flash_board.ps1" `
    -BitFile $HOME/projects/riscv-soc-z7020/out/uart_test.bit -Verify
```

### 3.2 跑 CoreMark 并拿到分数（推荐）

```powershell
powershell -ExecutionPolicy Bypass -File "$TOOLS\run_coremark_board.ps1"
```

输出：

```
RESULT: PASS  ->  62.360916 iter/s = 1.247 CoreMark/MHz @ 50 MHz
```

> ⚠️ CoreMark 只跑约 11 秒，**必须先开串口再烧写**。该顺序已封装在脚本内，
> 不要改成"先烧后读"，否则输出会全部丢失。

### 3.3 只是读串口

```powershell
powershell -ExecutionPolicy Bypass -File "$TOOLS\read_serial.ps1" -Seconds 10
```

---

## 4. 脚本参考

### 4.1 `flash_board.ps1`

| 参数 | 默认 | 说明 |
|---|---|---|
| `-BitFile` | 空（用 WSL 脚本默认值） | 比特流的 **WSL 路径** |
| `-Retries` | 3 | 重试次数，**不建议设为 1** |
| `-Distro` | `AlmaLinux-8` | WSL 发行版 |
| `-WslScript` | `~/projects/riscv-soc-z7020/fpga/scripts/flash_board.sh` | WSL 侧脚本 |
| `-Verify` | 关 | 烧写成功后读串口 |
| `-VerifySeconds` | 5 | 串口读取时长 |

退出码：`0` 成功 / `1` 失败。

### 4.2 `run_coremark_board.ps1`

| 参数 | 默认 | 说明 |
|---|---|---|
| `-BitFile` | `out/coremark.bit` | WSL 路径 |
| `-Retries` | 3 | 烧写重试次数 |
| `-CpuMhz` | 50 | 换算 CoreMark/MHz 用 |
| `-ExpectIterations` | 700 | 与比特流编译参数不符会报警 |
| `-WaitResultSeconds` | 60 | 等 `CoreMark 1.0` 行超时 |
| `-FlashScript` | 同目录 `flash_board.ps1` | 一般无需指定 |

退出码：`0` 通过 / `1` 环境或烧写问题 / `2` 输出已抓到但校验失败。

校验内容：三路 CRC `0xe714` / `0x1fd7` / `0x8e3a`、`Correct operation validated`、迭代数。

### 4.3 `read_serial.ps1`

| 参数 | 默认 | 说明 |
|---|---|---|
| `-PortName` | 自动识别 | 可强制指定，如 `<COM_PORT>` |
| `-Seconds` | 6 | 读取时长 |
| `-Baud` | 115200 | 波特率 |

退出码：`0` 有数据 / `2` 无数据（提示 PL 未配置或接线问题）。

---

## 5. 工作原理

```
Windows PowerShell
  │ 1. 从 usbipd list 解析 0403:6014 的 busid（每次重启后会变）
  │ 2. 第 1 次不动附加状态；失败后才 detach/attach 复位 FTDI 芯片
  │ 3. 调 WSL 脚本 ↓
  ▼
WSL (root)
  │ 4. 清理 /tmp/digilent-adept2-*，起 hw_server
  │ 5. 健康门禁：共享段必须为 8 个，否则重试（DPCOMM 初始化有偶发竞态）
  │ 6. 单会话内 connect → jtag targets → fpga -f
  │    绕过 xsdb 的 rlwrap 层（非 TTY 下会段错误，表现为毫无输出）
  ▼
Windows PowerShell
  │ 7. 读串口（跑分场景下是提前开好的后台抓取）
```

三条不可改的约束：

1. **Adept 共享段必须等于 8** —— 少于此数说明初始化失败，烧写必然报 `FTDMGR`
2. **扫描与烧写必须同一会话** —— 客户端一断开，hw_server 立即关闭电缆
3. **跑分必须先抓后烧** —— 结果在配置完成那一刻就开始输出

---

## 6. 故障速查

| 现象 | 含义 | 处理 |
|---|---|---|
| `bind` 报 "no device with busid" 但 list 能看到 | 驱动半绑定僵局 | 拔线 → `pnputil /remove-device "USB\VID_0403&PID_6014\201706300081"` → 插回 |
| 设备 1~2 秒周期闪断 | VBoxUSB stub 空转 | 同上 |
| `ADEPT_SEGMENTS: 1/2` | DPCOMM 竞态 | 脚本自动重试；仍败则 `usbipd detach`/`attach` |
| `JTAG_CHAIN: ... (closed)` | 电缆未就绪 | 复位 usbip（脚本 attempt 2+ 自动做） |
| 链中只有电缆、无 `xc7z020` | **正常**，不算失败 | 继续走 APU 目标烧写 |
| 串口 0 字节 | PL 未配置 / 掉电 / 接线错 | 重烧；查 12V；查 `R19 → RXD` |
| COM 号存在但打不开 | CH340 被禁用 | `pnputil /enable-device "USB\VID_1A86&PID_7523\8&1DC14B6F&0&7"` |

完整判据与实测证据见 `docs/jtag_flashing.md` 第 4、5 节。

---

## 7. 相关文档

| 文档 | 内容 |
|---|---|
| `docs/jtag_flashing.md` | 排障结论、三类根因、黄金流程、操作规范、排障对照表 |
| `docs/jm1_uart_wiring.md` | JM1 排针定位与接线表 |
| `docs/PLAN.md` | 工程主文档：板卡事实、阶段状态、CoreMark 实测、性能剖析 |
| `docs/mini_kernel.md` | 最小抢占式内核设计与板卡运行实测 |
| `docs/cnn_mnist_fpga.md` | int8 CNN MNIST 板卡验证（94.1 ms/张） |

---

## 8. 维护注记

- `.ps1` **只用 ASCII**。PowerShell 5.1 按 GBK 解析 UTF-8 中文会直接语法报错。
- 调 `wsl.exe` 时把输出全量重定向到文件再读（`*> $log`）。`wsl` 会把 `pkill` 的
  "Killed" 写到 stderr，PowerShell 会包成 `NativeCommandError` 并吞掉真实输出。
- PowerShell 调 PowerShell 时，被调脚本的 `Write-Host` 属 information stream，
  `2>&1` 抓不到；要用 `6>&1`，并以 `$LASTEXITCODE` 判定成败。
- 重启后 busid 会变（曾观察到 `3-14 → 2-14 → 3-14`），脚本每次重新解析，**不要写死**。

最后更新：2026-12-08
