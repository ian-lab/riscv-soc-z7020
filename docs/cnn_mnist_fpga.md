# CNN MNIST 推理：从训练到 Z7020 板卡验证

本文记录 int8 量化两层 CNN 在 MicroZus-20（XC7Z020-2CLG400I）上的端到端落地结果。

## 1. 结论

| 项目 | 结果 |
|---|---|
| 浮点训练准确率 | 96.6%（1000 张测试） |
| int8 定点准确率（主机） | 96.8% |
| **板卡实测** | **10/10 分类正确** |
| argmax 与参考一致性 | 10/10 |
| logits 最大偏差 | 1 个单位（int32 量纲） |
| 单张推理耗时 | **4,706,769 cycles = 94.1 ms @ 50 MHz** |
| 10 张总耗时 | 47,067,690 cycles = 941 ms |
| 综合结果 | WNS +3.035 ns，0 errors |
| 资源占用 | text 30 KB + bss 14 KB ≈ 44 KB / 64 KB BRAM |

## 2. 网络结构与量化方案

| 层 | 配置 | 权重（int8） |
|---|---|---|
| Conv1 | 1→8，3×3，same | 72 B |
| Pool1 | 2×2 平均池化 | — |
| Conv2 | 8→16，3×3，same | 1,152 B |
| Pool2 | 2×2 平均池化 | — |
| FC | 784→10 | 7,840 B |

量化采用 2 的幂 scale，全整数运算（int32 累加 + 算术右移），SoC 端无需浮点：

```
input=8  sw1=6  sw2=7  sw3=7  sa1=5  sa2=3  sa3=3
```

- 输入量化：`pixel >> 1`，含义为 `pixel/256`，scale = 2^-8
- 权重与激活均按满量程选 scale，bias 按 `2^(sw+sa)` 预缩放
- 池化用平均而非最大：反传严格线性、无 tie 歧义，且硬件实现只需 `sum >> 2`

## 3. 板卡实测输出

```
=== INT8 CNN MNIST INFERENCE ===
weights: w1=72 w2=1152 w3=7840 (int8)
shifts: input=8 sw1=6 sw2=7 sw3=7 sa1=5 sa2=3 sa3=3
case  0: label=7 pred=7 OK | logits=-31 -33 -12 10 -53 -23 -107 47 -23 -5
case  1: label=2 pred=2 OK | logits=-24 5 24 -29 -79 -21 -10 -58 -23 -88
case  2: label=1 pred=1 OK | logits=-35 20 -11 -25 -9 -33 -21 -10 -19 -38
case  3: label=0 pred=0 OK | logits=24 -66 -15 -44 -65 -23 -22 -26 -38 -25
case  4: label=4 pred=4 OK | logits=-31 -20 -21 -38 29 -54 -28 -13 -23 3
case  5: label=1 pred=1 OK | logits=-40 25 -15 -28 -9 -44 -33 -3 -21 -36
case  6: label=4 pred=4 OK | logits=-59 -8 -33 -42 21 -25 -54 -11 -1 -5
case  7: label=9 pred=9 OK | logits=-66 -31 -24 -22 -8 -11 -49 -30 -8 15
case  8: label=5 pred=5 OK | logits=-37 -72 -34 -52 -56 32 18 -68 -3 -35
case  9: label=9 pred=9 OK | logits=-43 -65 -34 -23 -18 -41 -77 -2 -5 16
RESULT: 10/10 correct, total 47067690 cycles, 4706769.0 cycles/image
```

与 `cnn_test.h` 中参考值逐位比对：36/100 个分量存在差异，全部为 ±1，最大偏差 1，argmax 全部一致。差异来源是池化舍入路径（C 端用舍入右移，Python 参考用截断），不影响分类决策。

## 4. 复现步骤

```bash
# 1. 交叉编译
bash scripts/build_sw.sh cnn_infer

# 2. 综合实现（内部会把 out/cnn_infer.hex 复制为 /tmp/prog.hex 供 BRAM 预载）
bash fpga/scripts/vivado_impl.sh cnn_infer
cp /tmp/riscv_impl/riscv_soc.bit out/cnn_infer.bit

# 3. 先开串口抓取，再烧写（顺序不可颠倒，程序会一次性播完结果）
#    Windows: tools/win 下脚本
#    WSL:      bash fpga/scripts/flash_board.sh out/cnn_infer.bit
```

烧写前建议先 `pkill -f hw_server` 并清理 `/tmp/digilent-adept2-*`，否则首次 `fpga -f` 必然报 `JTAG_CHAIN: (closed)`、`available targets: none`，第二次才成功。

## 5. 本次遇到的两个流程缺陷（已定位，非设计问题）

### 5.1 串口抓取用 ReadLine 会丢数据

`SerialPort.ReadLine()` 在 `ReadTimeout` 到期时抛出异常，**已从缓冲区取出的半截数据被丢弃**。日志表现为"零字节"，极易误判为板卡无输出或接线故障。

修正：改用 `Read(buf, 0, n)` 按字节读取并累积，见 `tools/win/capture_com4.ps1`。

### 5.2 JTAG 与 UART 通路的物理依赖

MicroZus-20 的板载 CP2102 接的是 **PS 的 MIO48/MIO49**，纯 PL 设计无法驱动。UART 必须经 JM1 排针外接 3.3V USB-TTL：

| JM1 引脚 | FPGA 信号 | 接适配器 |
|---|---|---|
| Pin 9（R19） | `uart_tx` | RX |
| Pin 10（T19） | `uart_rx` | TX |
| Pin 12 | — | GND |

TX/RX 必须交叉，GND 必须接，否则表现为完全无数据。这是 `uart_test` 之后的每一次上板验证都隐含依赖的接线条件。

## 6. 性能与后续优化方向

实测 94.1 ms/张，瓶颈是数据通路：RV32IM 无 FPU、无 SIMD，且所有激活与权重访问都走 AXI4-Lite（CPI 约 2.78，64% 周期在等访存）。

按收益排序的优化方向：

1. **权重与激活搬进 BRAM 直连端口**：当前 CPU 取指与数据都经 AXI4-Lite，若给数据侧开双端口 BRAM，访存停顿可显著下降（对应 PLAN.md P8 的存储层次改造）。
2. **conv 用 im2col 展平 + 循环展开**：当前实现按 `(f, oy, ox)` 三重循环逐点取数，展开后可复用寄存器，减少重复取指。
3. **定点乘加指令扩展**：在 RV32IM 上增加 `mac` 类自定义指令，单条指令完成一次 int8 MAC，理论上卷积部分可提速数倍。
4. **DSP48 脉动阵列**：把卷积卸载到 PL 侧阵列，CPU 只负责调度，这是从"能跑"到"能实时"的分界点。

前两项属于软件与存储层次优化，改动局部、风险低；后两项需要动 RTL，建议在软件侧优化见顶后再启动。

## 7. 相关文档

- `docs/PLAN.md`：工程主文档（P8b 阶段状态、地址映射、性能剖析）
- `docs/mini_kernel.md`：板卡程序运行环境（内核与任务模型）
- `docs/jtag_flashing.md`：烧写链路排障（`flash_and_retry.sh` 与 Adept 门禁）
- `docs/jm1_uart_wiring.md`：JM1 串口接线（板卡输出依赖）
