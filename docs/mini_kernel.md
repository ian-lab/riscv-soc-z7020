# 最小抢占式内核（MicroZus RV32IM）

一个从零实现的教学型最小内核，直接跑在自研 RV32IM SoC 上。利用现有 CLINT `mtime` 产生 1 ms 周期tick，实现完整上下文保存、轮转调度、任务延时与主动让出。

## 1. 设计要点

| 项目 | 实现 |
|---|---|
| 调度 | 轮转（round-robin），1 ms 时间片 |
| 时钟源 | CLINT `mtime` / `mtimecmp`，50 MHz 下每 50000 周期一次 tick |
| 上下文 | 32 个通用寄存器 + `mepc` + `mstatus`，共 144 字节/任务 |
| 任务栈 | 每任务 2048 字节独立栈（TCB 内嵌） |
| 任务数 | 最多 4 个 |
| 内存占用 | text 11.7 KB + bss 8.1 KB（64 KB BRAM 内） |
| 陷阱入口 | `sw/kernel/context.S` 强符号，覆盖 `crt0.S` 的弱符号默认入口 |

**关键机制**：`mscratch` 保存当前 `tcb_t*`。陷阱入口把全部寄存器压入当前任务栈，更新 `tcb->sp`，调用 C 调度器 `kernel_trap_c`，再从新任务栈恢复并 `mret` 返回。每个任务上下文单独保存 `mstatus`，因此 `mret` 恢复 MIE 时互不干扰。

## 2. 文件

| 文件 | 职责 |
|---|---|
| `sw/kernel/kernel.h` | 接口、TCB 定义、上下文帧偏移（C 与汇编共享的契约） |
| `sw/kernel/kernel.c` | 调度器：初始化、任务创建、tick、轮转、延时、统计 |
| `sw/kernel/context.S` | 完整上下文陷阱入口与首次任务装载 |
| `sw/kernel/shell.c` | 实验性命令行（见第 5 节已知限制） |
| `sw/apps/kernel_demo.c` | 4 任务演示，仿真中 3 tick 自动 PASS |
| `sw/apps/kernel_demo.srcs` | 构建清单，把内核源文件纳入编译 |
| `sw/apps/kernel_board.c` | **板卡永久运行版**：4 任务 + 周期性调度统计上报，不调用 `soc_exit` |
| `sw/apps/kernel_board.srcs` | 板卡版构建清单 |
| `tools/win/run_kernel_board.ps1` | Windows 一键：先抓串口 → JTAG 烧写 → 解析内核上报并校验 |

## 3. 构建与运行

```bash
# 编译（工具链：xpack-riscv-none-elf-gcc-15.2.0）
bash scripts/build_sw.sh kernel_demo

# SoC 仿真（默认 40 ms 超时足够，3 tick 后自动 PASS）
bash scripts/run_sim.sh soc APP=kernel_demo
```

预期结果：

```
==== SOC RESULT: PASS  (cycles≈180000) ====
```

演示程序把结果编码到 `SIM_FAIL_ID`：高 16 位为 ticks，低 16 位为 switches。本 SoC 仿真约 1 ms/tick，3 tick 内完成 4 任务轮转，因此至少 2 次上下文切换。

## 4. API

```c
void kernel_init(void);
void kernel_add_task(task_fn_t fn, uint32_t arg);   // fn: void (*)(uint32_t)
void kernel_start(void);                             // 不返回
void kernel_delay(uint32_t ms);                      // 挂起指定 ms，可被抢占
void kernel_yield(void);                             // 主动让出（最大延迟 1 tick）
uint32_t kernel_ticks(void);
uint32_t kernel_switches(void);
uint32_t kernel_current_id(void);
```

示例：

```c
static void blink(uint32_t arg) {
    for (;;) {
        GPIO_LED ^= 1;
        kernel_delay(200);       // 200 ms
    }
}
int main(void) {
    kernel_init();
    kernel_add_task(blink, 0);
    kernel_add_task(shell_task, 0);
    kernel_start();
}
```

## 5. 已知限制与踩坑记录

0. **TCB 中被 tick 异步修改的字段必须是 `volatile`**（最严重的一个 bug）。`state` / `delay_ticks` / `yield_requested` 由 tick 中断在 `kernel_tick()` 中修改，在 `kernel_delay()` / `kernel_yield()` 的等待循环中读取。若不加 `volatile`，`-O2` 会把

   ```c
   self->state = 2;
   while (self->state == 2) ;   // 被优化成 while(1) -> j self
   ```

   优化成无条件死循环（反汇编为 `mepc=0xff8` 处的 `j ff8`）。后果：所有任务进入 `kernel_delay` 后永久卡死，tick 停止推进（实测 100 ms 仿真只到 tick=3），AXI 读次数暴涨到 5.7 万笔。修正：在 `kernel.h` 的 TCB 定义中给这三个字段加 `volatile`。此前 `kernel_demo` 的"3 tick PASS"是假象——monitor 首次被调度时 `kernel_ticks()` 恰好≥3 便直接 `soc_exit()`，从未真正验证 `kernel_delay` 能返回。完整定位过程见 `docs/kernel_delay_volatile_bug.md`。

1. **不要用 `irq_disable()` 包裹长打印**。本内核在 trap 时保存/恢复完整 `mstatus`。若在关中断窗口内发生 tick，恢复后 MIE 会被上下文帧里的关中断值覆盖，导致全局中断永久关闭（死锁）。多任务输出允许偶发交错。

2. **shell 任务为实验性**。`shell_task` 轮询 `UART_STAT` 会产生大量 AXI 读（实测 3.5 万笔/40 ms），与 tick 中 `mtimecmp` 写入竞争 AXI 总线，可能导致 tick 停滞。稳定版 demo 默认不启用 shell。后续若需启用，应：(a) 给 UART 加接收中断（需先实现 PLIC），或 (b) 降低轮询频率并改用非阻塞查询。

3. **延时精度**：`kernel_delay(ms)` 以 tick（1 ms）为最小单位，误差 ≤ 1 tick。

4. **无优先级、无 IPC**：内核刻意保持最小，只有轮转调度和延时；没有信号量、消息队列、优先级。适合作为理解抢占式调度原理的载体，不适合生产用途。

5. **RWX 链接警告**：`ld` 提示 LOAD segment 为 RWX，这是 `link.ld` 把代码/数据都放进单一 RAM 段所致，对功能无影响。

## 6. 板卡运行（已验证）

`kernel_demo` 在 3 tick 后调用 `soc_exit()`（仿真专用退出口），不能用于板卡。板卡使用 `kernel_board.c`：永久运行，启动阶段前 40 tick 每 tick 打印一次，之后转为每 200 tick（200 ms）打印调度统计。

```bash
# 1) 编译
bash scripts/build_sw.sh kernel_board

# 2) Vivado 综合实现，把程序固化进 BRAM，生成 bit 流
bash fpga/scripts/vivado_impl.sh kernel_board
#   产物 /tmp/riscv_impl/riscv_soc.bit，复制到 out/kernel_board.bit

# 3) Windows 一键烧写 + 抓串口（先抓后烧，避免丢失启动输出）
powershell -ExecutionPolicy Bypass -File `
  \<PROJECT_ROOT>\tools\win\run_kernel_board.ps1
```

### 实测结果（2026-12-09，Z7020 板卡，<COM_PORT> @ 115200）

```
RESULT: PASS - preemptive scheduler running on board
reports        : 7
first tick/sw  : 3 / 3
last  tick/sw  : 654 / 654
last  a/b/c    : 187 / 187 / 94
elapsed ticks  : 651
switches/delta : 651
```

判据含义：

- **tick 与 switches 全程 1:1**（651/651）——每个 tick 都发生一次上下文切换，是抢占调度的直接证据。
- **三任务计数独立增长**——a、b、c 都是独立任务，各自被调度执行。
- **a=b、c≈a/2**——4 任务轮转一圈需 4 tick，delay(2)/delay(3) 短于一圈故 a、b 相等；delay(5) 跨两圈故 c 约为一半。这符合单核时间片调度语义（判据用 `a>=b>c`，不是 `a>b>c`）。

脚本要点：`run_kernel_board.ps1` 先开串口后台 Job 再烧写（JTAG 烧写有 1 次 Adept 竞态重试），解析时只取**最后一次** `starting scheduler` 之后的输出，避免混入上一轮仍在打印的残留数据。

## 7. 扩展路线

- **优先级调度**：在 TCB 增加 priority 字段，`pick_next` 选最高优先级就绪任务。
- **IPC**：基于关中断的临界区实现原子队列（注意第 5.1 节的 MIE 陷阱，临界区必须极短）。
- **UART 中断 + PLIC**：为 shell 增加真正的接收中断，消除轮询竞争（对应 PLAN.md 的 P8 项）。

## 8. 相关文档

- `docs/kernel_delay_volatile_bug.md`：第 5.0 条 volatile 死锁 bug 的完整定位记录
- `docs/PLAN.md`：工程主文档（P8a 阶段状态与验收判据）
- `docs/jtag_flashing.md`：板卡烧写链路（`run_kernel_board.ps1` 依赖的 JTAG 流程）
