# JTAG 烧写链路：排障结论与固化流程

本文记录 MicroZus XC7Z020 上 **Windows → usbipd → WSL → hw_server → JTAG** 这条烧写链路的
完整排障过程、三类根因，以及最终固化的脚本与操作规范。

> 结论先行：链路本身可用且已端到端验证。之前的反复失败不是硬件损坏，
> 而是 **三个独立隐患叠加**：usbipd 绑定状态被破坏、Adept 初始化竞态、xsdb 的 rlwrap 层段错误。
> 三者各自的表现都像"设备坏了"，极易误判。

---

## 1. 信号链与环境

```
Windows(PowerShell)
  │  usbipd.exe  ── USB 物理设备 0403:6014 (FT232H, Digilent JTAG-HS2 固件)
  │      │
  │      └─ TCP 127.0.0.1:3240 ──┐
  │                                ▼
WSL2 (AlmaLinux-8)  vhci_hcd ← usbip 隧道 → /dev/bus/usb/001/00x
  │                                │
  │                                ▼
  └─ hw_server (Xilinx SDK 2018.3) ── Digilent DJTG 后端 ── JTAG 链
                                          ├─ arm_dap  (idcode 4ba00477)
                                          └─ xc7z020  (idcode 23727093)
```

| 项目 | 值 |
|---|---|
| JTAG USB 设备 | `0403:6014`，FT232H，`MaxPower 500mA`（**总线供电**） |
| 板子供电 | 12V 适配器，**与 JTAG 供电相互独立** |
| WSL 发行版 | `AlmaLinux-8`，`systemd=true` |
| Xilinx 工具 | `$HOME/Xilinx/SDK/2018.3` |
| 依赖库路径 | `LD_LIBRARY_PATH=.../SDK/2018.3/lib/lnx64.o` |
| 串口（PL UART） | CH340 USB-TTL，115200 8N1，接线见 `jm1_uart_wiring.md` |

**关键认知**：FT232H 是总线供电，所以 **板子 12V 关掉时它照样枚举**。
"USB 能看到设备"不等于"板子上电"，也不等于"FPGA 在链上"。

---

## 2. 快速使用（固化脚本）

脚本位于工程仓库 **`tools/win/`**（WSL 路径
`$HOME/projects/riscv-soc-z7020/tools/win`），Windows 侧用 UNC 访问。
先设一个变量省掉长路径：

```powershell
$TOOLS = "\<PROJECT_ROOT>\tools\win"
```

### 2.1 一键烧写 + 串口验证

```powershell
powershell -ExecutionPolicy Bypass -File "$TOOLS\flash_board.ps1" -Verify
```

### 2.2 其他用法

```powershell
# 仅烧写
powershell -ExecutionPolicy Bypass -File "$TOOLS\flash_board.ps1"

# 指定比特流（注意是 WSL 路径）
powershell -ExecutionPolicy Bypass -File "$TOOLS\flash_board.ps1" `
    -BitFile $HOME/projects/riscv-soc-z7020/out/uart_test.bit -Verify

# 增加重试次数（设备不稳定时）
powershell -ExecutionPolicy Bypass -File "$TOOLS\flash_board.ps1" -Retries 5 -Verify

# 只读串口
powershell -ExecutionPolicy Bypass -File "$TOOLS\read_serial.ps1" -Seconds 10
```

### 2.3 脚本清单

| 文件 | 位置 | 职责 |
|---|---|---|
| `flash_board.ps1` | `tools/win/` | 编排：自动解析 busid → 按需复位 usbip → 调 WSL → 重试 → 可选串口验证 |
| `run_coremark_board.ps1` | `tools/win/` | **跑分专用**：先起串口后台抓取 → 再烧写 → 自动解析并校验 CRC |
| `run_kernel_board.ps1` | `tools/win/` | **内核板卡专用**：先抓串口 → 烧写 → 解析调度统计并校验 tick/switches |
| `read_serial.ps1` | `tools/win/` | 自动识别 CH340 端口并读串口 |
| `capture_com4.ps1` | `tools/win/` | 字节级串口抓取（`Read(buf,0,n)` 累积，避免 `ReadLine` 超时丢数据） |
| `README.md` | `tools/win/` | 工具集入口文档：路径约定、参数表、故障速查 |
| `flash_board.sh` | `fpga/scripts/`（WSL 内） | 核心：清理 → 起 hw_server → 健康门禁 → 单会话扫描 + 烧写 |
| `flash_and_retry.sh` | `fpga/scripts/`（WSL 内） | `flash_board.sh` 的包装：前置清理（pkill hw_server + 清 Adept 段）+ 自动重试一次 |

> `run_coremark_board.ps1` 按 `$PSScriptRoot` 定位同目录的 `flash_board.ps1`，
> 所以 `tools/win/` 整体可以搬动或映射盘符运行。

### 2.3.1 跑 CoreMark（必须"先抓后烧"）

CoreMark `ITERATIONS=700` 只跑约 11 秒，**从 FPGA 配置完成那一刻开始计时**。
若烧写完才打开串口，输出基本全部丢失。所以顺序必须是：

```powershell
powershell -ExecutionPolicy Bypass -File "$TOOLS\run_coremark_board.ps1"
```

脚本内部：开启串口后台作业 → 调用 `flash_board.ps1` → 轮询日志等 `CoreMark 1.0` 行出现
→ 停止作业 → 解析 `Iterations/Sec`、三路 CRC → 校验 `0xe714/0x1fd7/0x8e3a` →
换算 `CoreMark/MHz = iter/s / 50`。

退出码：`0` 通过 / `1` 环境或烧写问题 / `2` 输出已抓到但校验失败。

预期结果：

```
RESULT: PASS  ->  62.360916 iter/s = 1.247 CoreMark/MHz @ 50 MHz
```

### 2.4 脚本的预期输出

```
===== attempt 1 / 3 =====
busid = 2-14
BITFILE: $HOME/projects/riscv-soc-z7020/out/uart_test.bit (4045668 bytes)
ADEPT_SEGMENTS: 8 (expect 8) [try 1]
JTAG_CHAIN:   1  Digilent JTAG-HS2 201706300081
target:   1* APU
FLASH_RESULT: OK
===== FLASH OK =====
UART_BYTES=144
HB 4  mtime=200938371  led=1
===== VERIFY OK =====
```

---

## 3. 黄金流程（脚本内部做的事）

每一步都对应一个踩过的坑，**不要简化**。

### 步骤 0：定位 busid（每次重启后必须重查）

USB 拓扑在重启后会重新编号：

| 设备 | 重启前 | 重启后 |
|---|---|---|
| JTAG | `3-14` | `2-14` |
| CH340 | `3-7` | `2-7` |
| Hub | `Hub_#0003` | `Hub_#0002` |

脚本用正则从 `usbipd list` 自动解析 `0403:6014` 的 busid，不需要手工改。

### 步骤 1：按需复位 usbip 附加

- **第 1 次尝试：不动附加状态**（实测成功率最高）
- **第 2 次起**：`usbipd detach` + `attach`，再等 4 秒

```powershell
usbipd detach --busid 2-14
Start-Sleep -Seconds 2
usbipd attach --wsl --busid 2-14
Start-Sleep -Seconds 4
```

`attach`/`detach` **不需要管理员**；`bind` 需要。

### 步骤 2：清理共享段并启动 hw_server

```bash
pkill -9 -x hw_server
pkill -9 -f 'lnx64.o/hw_server'
sleep 2
rm -f /tmp/digilent-adept2-* /dev/shm/digilent-adept2-*
setsid nohup hw_server -s tcp::3212 > /tmp/hw_flash.log 2>&1 < /dev/null &
sleep 10
```

必须 **root 运行**，并 `chmod 666 /dev/bus/usb/001/*`（本机 `systemd-udevd` 被 masked，udev 规则不生效）。

### 步骤 3：Adept 健康门禁（核心判据）

```bash
ls /tmp/digilent-adept2-* | wc -l
```

| 结果 | 含义 |
|---|---|
| **8** | 初始化成功，可继续 |
| **1**（0 字节 `shm-dvtbl`） | DPCOMM 初始化失败，必报 `FTDMGR wasn't properly initialized` |
| **2** | 同上，初始化中断 |

脚本在烧写**之前**内部重试最多 3 次。重试只发生在烧写开始前，不违反下面的单会话约束。

### 步骤 4：单会话完成扫描与烧写

`connect` → `jtag targets` → `fpga -f` 必须在**同一次 xsdb 会话**内完成。
客户端一断开会话，hw_server 会立即关闭电缆，第二次连接只能看到空链。

```tcl
connect -host 127.0.0.1 -port 3212
set chain [jtag targets]
puts "JTAG_CHAIN: $chain"
if {[string first "Digilent" $chain] < 0} { puts "FAIL: cable not enumerated"; exit 3 }
set ok 0
foreach filt {{name =~ "*APU*"} {name =~ "*xc7z020*"}} {
    if {[catch {targets -set -nocase -filter $filt} e]} { continue }
    if {![catch {fpga -f $BIT} err]} { set ok 1; break }
}
```

**注意**：`jtag targets` 有时只列出电缆、不列 `xc7z020`，但经 APU 目标 `fpga -f` 仍可成功。
所以门禁只要求"电缆可见"，**不要**因为看不到 `xc7z020` 就判定失败。

### 步骤 5：绕过 rlwrap 调用 xsdb

`xsdb` 是个 bash 包装脚本，内部用 `rlwrap` 包了一层。**非交互（无 TTY）环境下 rlwrap 会随机段错误**，
表现为 **xsdb 完全没有输出**（不是报错）。必须直接调底层 loader：

```bash
$HOME/Xilinx/SDK/2018.3/bin/loader -exec rdi_xsdb <tcl 文件>
```

---

## 4. 三类故障与根因

### 故障 A：`usbipd list` 里设备反复闪断（1~2 秒周期）

**现象**

```
22:49:15  pnp=OK/Present=True     usbipd=IN_USBIPD
22:49:17  pnp=Unknown/Present=False  usbipd=absent
22:49:19  pnp=OK/Present=True     usbipd=IN_USBIPD
```

`usbipd bind --busid 2-14` 报 `There is no device with busid '2-14'`，
但 `usbipd list` 明明能看到它。

**根因**：之前执行过 `usbipd bind --force` 且中途被中断，设备驱动停留在 **VBoxUSB stub**
但 usbipd 数据库里**没有绑定记录**。stub 已加载却无法完成初始化，Windows 反复复位设备。

**修复**（管理员）：

```powershell
# 1) 先拔掉 JTAG 线
pnputil /remove-device "USB\VID_0403&PID_6014\201706300081"
# 2) 插回，等 5 秒
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'VID_0403' } |
    Select-Object Status,FriendlyName
```

预期恢复为标准 FTDI 驱动：`Status=OK  FriendlyName=USB Serial Converter`。

**判据**：`bind` 返回 `Access denied`（说明设备被找到）是正常的；
返回 `There is no device` 才是真找不到。

### 故障 B：`ADEPT_SEGMENTS` 只有 1 或 2

**现象**：`jtag targets` 为空，或报
`ftdidb_lock failed: FTDMGR wasnt properly initialized` +
`Initialization of the DPCOMM library failed`。

**根因**：DPCOMM 初始化存在**偶发竞态**，与权限无关。
以 root 运行并不保证成功，失败是随机的。

**修复**：脚本内部重试 3 次；仍失败则 `usbipd detach`/`attach` 复位后再试。

### 故障 C：xsdb 无任何输出

**现象**：`xsdb` 既无 stdout 也无 stderr，退出但不产生任何结果。

**根因**：`rlwrap` 包装层在无 TTY 环境下段错误。

**修复**：改用 `loader -exec rdi_xsdb`。脚本已内置，并保留 `xsdb` 回退分支。

### 附带问题：CH340 串口"假正常"

`pnputil /disable-device` 后若 `/enable-device` 未生效，会残留
`ProblemCode=22 (CM_PROB_DISABLED)`，而 **`[SerialPort]::GetPortNames()` 仍会列出该 COM 号**，
极易误判为端口正常。

**三重判据**（任一命中即为异常）：

1. `Win32_SerialPort` 查不到该 COM 号
2. `DEVPKEY_Device_PortName` 属性缺失
3. 底层 `CreateFile("\\.\<COM_PORT>")` 返回 `err=1 ERROR_INVALID_FUNCTION`

**修复**：

```powershell
pnputil /enable-device "USB\VID_1A86&PID_7523\8&1DC14B6F&0&7"
```

---

## 5. 排障对照表

| 现象 | 含义 | 处理 |
|---|---|---|
| `bind` 报 "no device with busid" 但 list 能看到 | 驱动半绑定僵局 | 拔线 → `pnputil /remove-device` → 插回 |
| 设备 1~2 秒周期闪断 | VBoxUSB stub 空转 | 同上 |
| `ADEPT_SEGMENTS: 1/2` | DPCOMM 竞态 | 脚本重试；仍败则复位 usbip |
| `JTAG_CHAIN: ... (closed)` + `available targets: none` | 电缆被关闭 | 复位 usbip（attempt 2+ 路径） |
| xsdb **完全无输出** | rlwrap 段错误 | 用 `loader -exec rdi_xsdb` |
| 链中只有电缆、无 `xc7z020` | **正常运行状态** | 继续走 APU 烧写 |
| `lsusb` 无设备但 Windows 有 | usbip 隧道断开 | `usbipd detach`/`attach` |
| 串口 0 字节 | PL 未配置 / 掉电 / 接线错 | 重烧；查 12V；查 R19→RXD |
| COM 号存在但打不开 | CH340 被禁用 | `pnputil /enable-device` |

---

## 6. 已知限制

1. **PL 配置是 SRAM，掉电即丢**。每次断电/复位后都需要重烧，脚本可以反复跑。
2. **`djtgcfg` 不可用**。`Adept Runtime 2.30.4` **只装驱动**（install.log 显示仅
   `PnPUtil install dmodusb/ftdibus/ftdiport/digiftdibus/digiftdiport`），
   目录下无 `djtgcfg.exe`、无 `djdll.dll`。要用 `djtgcfg` 必须另装 **Adept System 2.27.9**。
   当前走 WSL + xsct 路线，无需它。
3. **usbip 隧道生命周期绑在 WSL 虚拟机上**。主机睡眠/休眠、`wsl --shutdown`、
   或 usbipd 服务重启都会断开隧道，需重新 `attach`。
4. **`usbipd attach --wsl` 时 usbipd 会尝试重启设备**。若 Windows 侧仍有进程持有句柄，
   会被否决（`CR_REMOVE_VETOED: PNP_VetoOutstandingOpen`），导致 FTDI 芯片停在中间态。
   此时物理拔插是最可靠的复位手段。

---

## 7. 操作规范（避免重复踩坑）

| 不要做 | 应这样做 |
|---|---|
| 设备 `Attached` 时执行 `bind --force` | 先 `detach`，再 `unbind`，再 `bind` |
| 反复插拔后立刻 `bind` | 插拔后等 3~5 秒，确认 `usbipd list` 里 VID:PID 正确 |
| 用 `--force` 处理正常设备 | 仅在报 "Device busy" 时用，且事后必须验证描述符为 `0403:6014` |
| 反复 `kill -9 hw_server` 后立即重试 | 先 `usbipd detach`/`attach` 复位芯片再试 |
| 分两次调用 xsdb 做扫描和烧写 | 合并进同一个 TCL 会话 |
| 用 `xsdb` 包装脚本做自动化 | 用 `loader -exec rdi_xsdb` |
| `.ps1` 里写中文注释 | 只用 ASCII（PS 5.1 按 GBK 解析 UTF-8 会语法报错） |
| `& wsl @args 2>&1 \| Out-String` 捕获输出 | `& wsl @args *> $log` 落盘后再读文件 |

---

## 8. 附录：常用检查命令

```bash
# 设备是否在 WSL 里（隧道正常）
wsl -d AlmaLinux-8 -u root -- bash -lc \
  'lsusb | grep 0403; sed -n 2p /sys/devices/platform/vhci_hcd.0/status'
# sta=006 表示 VDEV_ST_USED（端口占用正常）

# Adept 初始化健康判据
wsl -d AlmaLinux-8 -u root -- bash -lc 'ls /tmp/digilent-adept2-* | wc -l'

# 手动扫描 JTAG 链（注意用 loader，不要用 xsdb）
wsl -d AlmaLinux-8 -u root -- bash -lc '
  export LD_LIBRARY_PATH=$HOME/Xilinx/SDK/2018.3/lib/lnx64.o
  $HOME/Xilinx/SDK/2018.3/bin/loader -exec rdi_xsdb \
    -eval "connect; jtag targets; exit"'
```

```powershell
# Windows 侧状态
usbipd list
Get-PnpDevice -PresentOnly | Where-Object { $_.InstanceId -match 'VID_0403' }

# 串口
[System.IO.Ports.SerialPort]::GetPortNames()
```

---

## 9. 本文结论的证据来源

| 结论 | 证据 |
|---|---|
| Adept 段数必须为 8 | 同一命令 `ls /tmp/digilent-adept2-* \| wc -l` 成功时得 8、失败时得 1，与 `FTDMGR` 报错一一对应 |
| rlwrap 段错误 | `/tmp/flash_xsdb.log` 中 `Segmentation fault (core dumped)`，指向 xsdb 第 82 行 rlwrap 调用 |
| 单会话约束 | 分两次调用时第二次必现 `Digilent JTAG-HS2 (closed)` + `available targets: none` |
| 重试必要性 | 实测 attempt1 报 `available targets: none`，attempt2 复位 usbip 后 `FLASH_RESULT: OK` |
| 设备闪断 | 1.5 秒间隔采样 14 次，`Present` 在 True/False 间交替 7 次 |
| CH340 假正常 | `GetPortNames()` 含 <COM_PORT>，但 `Win32_SerialPort` 无、`PortName` 属性缺、`CreateFile` 返回 err=1 |
| 烧写与串口可用 | `PROGRAM_RESULT: OK`，串口 `HB 1→5`，`mtime` 每秒递增约 5.01e7（50 MHz） |

---

## 10. 相关文档

- `docs/jm1_uart_wiring.md`：JM1 排针定位与 USB-TTL 接线表
- `docs/mini_kernel.md` / `docs/cnn_mnist_fpga.md`：板卡运行实例（均依赖本文的烧写流程）
- `tools/win/README.md`：Windows 侧工具集参数表与故障速查
