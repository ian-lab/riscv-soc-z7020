# 一次 `-O2` 优化导致的任务死锁：定位与修复

**日期**：2026-12-09  **平台**：自研 RV32IM SoC（MicroZus），Z7020 板卡 + VCS 仿真
**结论**：TCB 中被 tick 中断异步修改的字段缺少 `volatile`，`-O2` 把 `kernel_delay` 的等待循环优化成无条件死循环。加 `volatile` 后修复，仿真与板卡均验证通过。

## 1. 现象

板卡烧写 `kernel_board.bit` 后，串口只打印启动横幅，**无任何周期性调度上报**；无异常打印（排除 trap/非法指令）。

## 2. 定位：证据链

| 步骤 | 证据 | 推断 |
|---|---|---|
| 仿真复现 | 100 ms 仿真 tick 只到 3，`mepc=0xff8`，AXI 读 5.7 万笔 | 不是板卡特有问题；`mepc` 指向 `kernel_delay` 的 `while (self->state == 2)` 自循环 |
| 排除定时器 | `mtime=4999995`, `mtimecmp=5023203`（差 23208 < 50000） | CLINT 比较值在正常更新，tick 中断确实产生——不是定时器停摆 |
| 排除调度器 | 无 shell 版本能正常轮转到 3 tick | `kernel_tick` / `pick_next` 逻辑本身正确 |
| 反汇编 | `0xff8` 处为 `j ff8`（无条件跳转） | **编译器把 `while (state==2)` 优化成了 `while(1)`** |

关键矛盾：`mtimecmp` 持续更新说明 tick 一直在跑，但任务读到的 `state` 永远是 2——因为循环已不再读取内存。

## 3. 根因

`sw/kernel/kernel.h` 的 TCB 字段未声明 `volatile`：

```c
uint32_t   delay_ticks;     // 由 tick 中断修改
uint8_t    state;           // 由 tick 中断修改
uint8_t    yield_requested; // 由 tick 中断修改
```

`kernel_delay()` 源码：

```c
self->state = 2;
while (self->state == 2) ;   // 期望 tick 把 state 改回 1
```

`-O2` 下编译器认为 `state` 赋值后未被本函数改变，将读取缓存进寄存器，循环退化为 `j self`。tick 修改的是内存中的 `state`，循环感知不到。

**为何此前"3 tick PASS"是假象**：`kernel_demo` 的 monitor 首次被调度时 `kernel_ticks()` 恰好 ≥3，立即 `soc_exit()`，从未验证 `kernel_delay` 能否返回——掩盖了该 bug。

## 4. 修复

一个改动：`kernel.h` 中三个字段加 `volatile`。

```c
volatile uint32_t delay_ticks;
volatile uint8_t  state;
volatile uint8_t  yield_requested;
```

`volatile` 不改变结构体布局（汇编通过偏移 0 访问 `sp`，不受影响），仅强制每次循环真实读内存。

## 5. 验证

| 场景 | 修复前 | 修复后 |
|---|---|---|
| 仿真 tick | 卡在 3 | 3 → 17 → 31 → 45 … |
| 仿真 `mepc` | `0xff8`（`j self`） | `0x100c`（正常任务代码） |
| 仿真 AXI 读 | 57257（疯狂轮询） | 411517（正常调度负载） |
| 板卡 tick/sw | 无上报 | 3 → 654，`switches` 651/651 与 tick 1:1 |
| 板卡任务计数 | 无 | a=187, b=187, c=94（独立增长） |

板卡判据 `RESULT: PASS`。a=b、c≈a/2 符合单核轮转：一圈 4 tick，delay(2)/(3) 短于一圈故相等，delay(5) 跨两圈故减半。

## 6. 通用规则

1. **凡被中断/另一上下文异步修改、在循环中轮询的变量，必须 `volatile`**。典型：就绪标志、延时计数、队列索引。
2. **"等待条件"循环的汇编要核对**：出现 `j self` 即是被优化成死循环的信号。
3. **仿真用短退出条件会掩盖长时 bug**：`kernel_demo` 的 3-tick `soc_exit` 让死锁躲过了验证；长期运行场景必须单独测。
4. `volatile` 只保证可见性、不保证原子性；本平台 32 位对齐读写本身原子，故够用。

## 相关文档

- `docs/mini_kernel.md`：内核设计与踩坑记录（本文 bug 对应其第 5.0 条）
- `docs/PLAN.md`：工程主文档（P8a 阶段状态）
