# PS-PL 桥接 DDR3 方案评估

**日期**：2026-12-09　**状态**：方案评估（未实施）
**关联**：`docs/PLAN.md`「遗留问题 1：访存太慢」「阶段 P8」

---

## 1. 结论先行

**PS 侧必须引入，且没有真正的"不引入"选项。**

MicroZus-20 的 DDR3（两颗 H5TQ4G63CFR-RDC，共 1 GB，32 位）物理上只连接到
Zynq PS 的**硬核 DDR 控制器**，使用 Bank502 专用 IO（手册 2.7.3、表 2-18/2-19）。
PL  fabric 无法绕过 PS 直接驱动这些引脚——"PL 直连 DDR3"在这块板上不存在。

因此问题不是"要不要引入 PS 侧"，而是**引入到什么深度**。三个档位：

| 档位 | PS 参与深度 | 能否用 DDR3 | 工程量 |
|---|---|---|---|
| A：仅 DDR 初始化 | FSBL 只跑 DDR 校准，PS 不参与系统 | ✅ | 中 |
| B：PS 从属代理 | PS 跑裸机代理，经 AXI HP 从口代 PL 访存 | ✅ | 中大 |
| C：PS 主系统 | PS 跑完整系统（Linux/RT-Thread），PL 作外设 | ✅ | 大 |

**推荐 A 作为第一步**：它恰好解决当前最大瓶颈（数据访存慢，IPC 0.359），
同时最大程度保留"纯 PL、PS 不参与系统"的既有架构决策。

---

## 2. 板卡事实（核实依据）

| 项 | 值 | 来源 |
|---|---|---|
| DDR3 颗粒 | H5TQ4G63CFR-RDC ×2，单片 512MB，共 **1 GB（4Gbit）32 位** | 手册表 2-18 |
| 连接方式 | PS 硬核 DDR 控制器专用 IO，Bank502 | 手册 2.7.3 |
| 最高速率 | 533 MHz / 1066 Mbps | 手册 2.7.3 |
| 当前工程形态 | 纯 PL 单比特流（`fpga/scripts/vivado_impl.sh`），无 PS 配置 | 仓库现状 |
| 启动模式 | SW4 拨码支持 JTAG / QSPI / SD（手册表 2-2） | `docs/PLAN.md` 板卡事实 |

**关键含义**：
1. 现有 `impl.tcl` 流程产出的 .bit **不含 PS 配置**，DDR 控制器处于未初始化状态，
   任何 DDR 访问都不会工作。
2. 要用 DDR3，工程必须升级为 **Zynq 设计**（PS + PL 集成），产出
   `.bit + .ltx + .hdf/.sdk设计`，烧写前需先加载 PS 配置（FSBL）。
3. 1 GB 容量相对当前 64 KB BRAM 是 **16384 倍**，可容纳帧缓冲、大模型权重、
   多任务堆栈等——这是 Zynq 相对普通 FPGA 的核心增值。

---

## 3. 三个档位详解

### 档位 A：PS 仅作 DDR 初始化代理（推荐第一步）

**形态**：FSBL（First Stage Boot Loader）只完成 DDR 控制器校准与初始化，
随后挂起/复位；PS 不运行任何应用。PL 侧通过 Zynq 集成模块的 **AXI HP**
端口发起 DDR 访问，物理地址落在 PS 内存映射（Zynq-7000 为 0x0010_0000 ~ 0xBFFF_FFFF，
具体以 TRM 为准）。

**PL 侧改动**：
- `fpga_top.v` 之上增加 Zynq PS 集成（Vivado IP Integrator 生成 Zynq7 processing system）
- SoC 的 AXI4-Lite master 增加一条到 DDR 的通路（或新增 AXI master 端口）
- 地址映射扩展：例如 `0x6000_0000` 起划 DDR 窗口（需避开 PS 保留区）

**软件侧改动**：
- 新增 FSBL 工程（Vivado SDK / Vitis），仅 DDR init
- 链接脚本增加 DDR 段；测试程序改为把数据放 DDR、代码仍在 BRAM

**烧写流程改动**：
- 现有 `flash_board.sh` 只烧 .bit；需增加 **PS 配置加载**（`.bit` 含 PS 配置时
  JTAG 一次烧入，或 `program_flash` 走 QSPI + FSBL.elf）
- SW4 拨码需从 JTAG 模式确认是否影响 PS 启动（JTAG 模式下 PS 通常不自动跑 FSBL，
  需 xsdb 手动 load）

**收益**：数据访存从"AXI4-Lite 到 BRAM 从口"变为"AXI 到 DDR 控制器"，
配合 PLAN 遗留问题 1 的"数据通路直连"改造，IPC 有望从 0.359 显著回升。
**代价**：引入 FSBL 构建链与 PS 配置烧写步骤，工程复杂度上升一档。

### 档位 B：PS 从属代理（AXI HP 从口）

**形态**：PS 跑一个裸机代理程序，PL 作为 AXI **master** 通过 HP 从口访问 PS，
PS 侧代理把请求转发到 DDR（或 PS 直接作为 DDR 的守门人）。

**适用场景**：需要 PS 对 DDR 访问做仲裁/保护（如多主共享、安全隔离）时。
对当前单核 SoC 属过度设计，**不推荐**作为第一步。

### 档位 C：PS 主系统

**形态**：PS 跑 Linux / RT-Thread / FreeRTOS，PL 的 SoC 作为 PS 的外设
（通过 AXI GP 口挂载），或完全独立跑在 PL 上、PS 负责 IO 与大内存管理。

**适用场景**：PLAN P8 已列的 RT-Thread 方向。这是"发挥板卡全部价值"的终局，
但引入完整 PS 软件栈（设备树、驱动、根文件系统），与当前"纯 PL 独立运行、
PS 不参与"的决策冲突最大，**工作量以周计**。

---

## 4. 与现有架构的冲突点（必须正视）

| 既有决策/现状 | 引入 PS 后的影响 |
|---|---|
| 「纯 PL 独立运行，PS 不参与」（PLAN 关键约束） | 档位 A/B/C 都打破此决策，需重新表述为"PL 为主、PS 仅供 DDR" |
| 单 .bit 烧写流程（`flash_board.sh`） | 需增加 PS 配置加载步骤；JTAG 模式下 FSBL 加载方式需验证 |
| 50 MHz K17 直接驱动、无 MMCM | PS 与 PL 交互跨时钟域，DDR 控制器时钟由 PS 管理，需重新评估 CDC |
| Vivado 2018.3（R3：SV 支持有限） | Zynq PS 集成本身支持；但 FSBL 工具链（SDK 2018.3）需确认可用 |
| WSL 7 GB 内存（R4） | Zynq 设计综合/实现资源占用上升，`-jobs` 限制更紧 |

---

## 5. 分阶段实施建议（若决定推进）

**阶段 A0：可行性验证（最小代价）**
1. 用 Vivado IP Integrator 新建 Zynq 设计，仅含 PS（DDR 配置 32 位、1 GB）
2. 生成 FSBL，JTAG 加载，确认 DDR 校准通过（读 0x1000_0000 验证）
3. 判据：FSBL 打印 DDR 初始化成功，xsdb 可读写 DDR 地址

**阶段 A1：PL-PS 通路打通**
1. PS 集成进 `fpga_top.v`，暴露 AXI HP 主口给 PL
2. PL 侧新增一个最小 AXI master 测试 IP，向 DDR 写/读回校验
3. 判据：PL 发起的 DDR 访问数据一致，无 X、无时序违例

**阶段 A2：SoC 接入**
1. 地址映射扩展 DDR 窗口；`riscv_soc.v` 增加 DDR 通路
2. 链接脚本/启动代码支持 DDR 数据段；test 程序迁移验证
3. 判据：现有 test_basic/test_fixes 在"代码 BRAM + 数据 DDR"下通过

**阶段 A3：性能验证**
1. 复测 CoreMark（数据放 DDR）与 IPC 剖析
2. 与 BRAM-only 基线对比，量化收益
3. 判据：CoreMark/MHz 提升可量化；若 DDR 延迟反而拖累，回退到"数据直连 BRAM"方案

---

## 6. 替代方案对比（不引入 PS 的访存优化）

如果**不想引入 PS 复杂度**，PLAN 遗留问题 1 的纯 PL 方案依然有效：

| 方案 | 预期收益 | 是否需 PS | 工作量 |
|---|---|---|---|
| 数据通路直连 BRAM 端口 B | IPC 0.359 → ~0.5（CoreMark/MHz 1.25→~2.0） | 否 | 小 |
| 1~2 KB 直接映射数据缓存 | → ~2.3 | 否 | 中 |
| load-use 记分板 | +10~20% | 否 | 中 |
| **PS-PL 桥接 DDR3（档位 A）** | 容量 64 KB → 1 GB；延迟取决于 DDR 控制器 | **是** | 中 |

**关键权衡**：纯 PL 方案解决的是**延迟**（访存停顿），DDR 方案解决的是**容量**
（1 GB vs 64 KB）。两者不互斥，但目标不同：
- 若目标是 CoreMark/CNN 性能 → 先做纯 PL 数据直连（小工作量、直接命中瓶颈）
- 若目标是跑大负载（帧缓冲、大模型、多任务堆栈）→ DDR 是必选项

---

## 7. 建议

1. **先做纯 PL 数据直连 BRAM**（PLAN 遗留问题 1 第一项）：工作量小、直接命中
   IPC 0.359 的根因，不引入任何 PS 复杂度。
2. **DDR3 作为独立方向评估**：若后续负载需要超过 64 KB 数据（如 CNN 大权重、
   帧缓冲、多任务），再启动档位 A；A0 阶段（仅 FSBL + DDR 校准）约 1~2 天
   可给出明确可行性结论。
3. 无论是否引入 PS，**现有烧写流程（`flash_board.sh`）都需要预留 PS 配置
   加载的扩展点**——这是引入 PS 前唯一值得先做的准备工作。

## 相关文档

- `docs/PLAN.md`：工程主文档（遗留问题 1、阶段 P8、关键约束）
- `docs/cnn_mnist_fpga.md`：CNN 系统集成（访存瓶颈同源，CPI 2.78）
- `docs/jtag_flashing.md`：烧写链路（引入 PS 后烧写流程的扩展基础）