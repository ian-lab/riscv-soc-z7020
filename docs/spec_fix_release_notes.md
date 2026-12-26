# 规范缺口修复变更说明（FENCE / mstatus）

**日期**：2026-12-09　**提交**：`96f74df`　**分支**：master
**影响范围**：`rtl/core/`（3 个文件）+ 新增回归测试 `sw/apps/test_fixes.S`
**验证状态**：全部测试 PASS，7 个自写程序重建通过

---

## 1. 变更摘要

本次全项目 review 报告了 4 个"规范符合性缺口"。经逐条对照实际 RTL 复核，
**只有 2 个是真实缺口**，已修复；另外 2 个属 review 误读（实现本就正确），
仅补充注释作为核实记录。所有改动均通过 VCS 仿真回归验证。

| # | 项目 | 复核结论 | 处理 |
|---|---|---|---|
| 1 | FENCE 立即数 | **真实缺口** | 修复 `rv_decoder.v` |
| 2 | mstatus 写掩码 | **真实缺口**（掩码部分） | 修复 `rv_csr.v` |
| 3 | BGE/BGEU 未实现 | 误判（已正确实现） | 仅补注释 |
| 4 | halfword load 扩展 | 误判（已正确实现） | 仅补注释 |

---

## 2. 真实缺口修复详情

### 2.1 FENCE / FENCE.I 立即数（`rtl/core/rv_decoder.v`）

**问题**：译码器把 `OPC_FENCE` 与 I-type/JALR/LOAD 共享同一条立即数生成分支：

```verilog
// 修复前
`OPC_IMM, `OPC_JALR, `OPC_LOAD, `OPC_FENCE:
    imm = {{20{instr[31]}}, instr[31:20]};
```

FENCE 指令的 `funct3`（bits[14:12]）本无立即数语义，但上述写法会把
`instr[31:20]` 当作偏移量。当 `f3=101` 时 `imm` 被错误生成为 `0xFFF`。
当前因 FENCE 译码为 NOP（`ctrl = CTRL_NOP`）而不触发，属**潜伏缺陷**；
一旦未来给 FENCE 增加语义（如 cache 维护），该错误立即暴露。

**修复**：FENCE 独立分支，强制 `imm = 0`：

```verilog
// 修复后
`OPC_IMM, `OPC_JALR, `OPC_LOAD:
    imm = {{20{instr[31]}}, instr[31:20]};
`OPC_FENCE:
    // FENCE/FENCE.I 无立即数语义，强制 imm=0（避免 funct3 被误当偏移）
    imm = 32'd0;
```

### 2.2 mstatus 写掩码含 WPRI 位（`rtl/core/rv_csr.v`）

**问题**：mstatus 写掩码为 `0x1888`，包含 bit12（SUM）。RV32 规范中
SUM 为 WPRI（Reserved Writes Preserve Values, Ignore Reads），软件写入
mstatus 时该位必须丢弃；原实现会错误保留软件写入的 bit12。

**修复**：掩码收紧为 `0x0888`（仅 bit3 MIE / bit7 MPIE 可写）：

```verilog
// 修复前
12'h300: mstatus <= csr_wdata & 32'h0000_1888;
// 修复后
12'h300: mstatus <= csr_wdata & 32'h0000_0888;
```

另在写仲裁块前补充注释，明确三条路径的优先级与互不覆盖关系：
1. **trap 优先**——硬件异常/中断入栈，CSR 写被屏蔽（core 侧 `ex_csr_we`
   已用 `!trap_take` 门控，此处 `else-if` 双保险）；
2. **mret 次之**——恢复 MPIE 并清 MPIE；
3. **其余情况**接受 CSR 写（仅掩码内的位生效）。

> 注：review 同时提到的"trap 与 CSR 写同拍竞态"经核实**不会触发**——
> `riscv_core.v` 中 `ex_csr_we = dx_valid && dx_ctrl[14] && !trap_take`
> 已在 core 侧门控，trap 当拍 CSR 写恒为 0。本次仅补注释，未改逻辑。

---

## 3. Review 误判项的核实记录（仅注释，无逻辑改动）

### 3.1 BGE/BGEU 分支（`rtl/core/riscv_core.v`）

复核发现分支条件表本就完整正确：

```verilog
3'b000: ex_br_cond =  ex_br_eq;    // BEQ
3'b001: ex_br_cond = !ex_br_eq;    // BNE
3'b100: ex_br_cond =  ex_br_lt;    // BLT
3'b101: ex_br_cond = !ex_br_lt;    // BGE
3'b110: ex_br_cond =  ex_br_ltu;   // BLTU
3'b111: ex_br_cond = !ex_br_ltu;   // BGEU
```

decoder 的非法判定是 `f3 == 3'b010 || f3 == 3'b011`（拒绝 RV32I 保留编码），
**不是** 110/111。`test_basic.S` 已有 `bge` / `bgeu` 测试且通过。
→ 补注释说明 010/011 在译码级已拦截，此处 default 仅作防护。

### 3.2 halfword load 扩展（`rtl/core/riscv_core.v`）

`wb_load_ext` 按指令 funct3 分派，LW 与 LHU 的 funct3 不同，不存在冲突：

```verilog
3'b000: LB  符号扩展
3'b001: LH  符号扩展
3'b010: LW  32 位原值（零扩展路径）
3'b100: LBU 零扩展
3'b101: LHU 零扩展 {16'd0, wb_word[15:0]}
```

`test_basic.S` 已有 `lhu` 测试（期望 32769）且通过。
→ 补注释明确各编码映射。

---

## 4. 新增回归测试 `sw/apps/test_fixes.S`

5 组测试，覆盖本次修复点与误判核实点（防未来回归）：

| # | 测试内容 | 关键断言 |
|---|---|---|
| 1 | FENCE/FENCE.I 各编码 | f3=000/001/011/101 与 imm=0xFFF 极限编码，无寄存器写副作用、顺序执行 |
| 2 | mstatus 写掩码 | 写 0x1888 / 全 1 后回读必须为 0x888 |
| 3 | CSRRS/CSRRC + trap | CSRRS 置 bit7、CSRRC 清 bit7；ecall 后 mstatus=0x88 |
| 4 | BGE/BGEU 双向 | 有符号/无符号、边界 0x80000000/-1/0，两方向均验证 |
| 5 | 访存扩展边界 | 0xFFFF8000 / 0x8000FFFF 经 lw/lhu/lh；0x80/0x7F 经 lb/lbu |

**测试编写踩坑记录**（均为测试代码自身缺陷，非 RTL 问题，供后续写测试参考）：

1. `bne t0, t1, fail` 比较两个**故意不等**的常量 → 必然失败。值保持检查
   应与期望常量比对（`li t2, 0x55555555; bne t0, t2, fail`）。
2. 哨兵寄存器被复用后仍用 `bne t2, x0, fail` 检查 → 需先置 0 再检查，
   或在复用前完成哨兵校验。
3. ecall 后预期 mstatus=0x80 **错误**。正确硬件行为：trap 入栈
   `MPIE <= MIE(=1)`、`MIE <= 0` → 0x88；mret `MIE <= MPIE(=1)` → 返回后
   仍 0x88。预期应为 **0x88**。
4. "不成立"分支控制流写反：`bge` 不成立时 fall through 到 `j fail` 是
   必然失败。正确模式：不成立 fall through 到 nottaken 标签继续，
   成立才跳转。

---

## 5. 验证结果

| 测试 | 模式 | 结果 | 备注 |
|---|---|---|---|
| test_basic | soc | PASS | cycles=575，AXI 写 6 / 读 7 |
| test_periph | soc | PASS | cycles=34991，AXI 写 19 / 读 2897 |
| test_axierr | soc | PASS | cycles=46，AXI 写 3 / 读 2 |
| test_fixes | core + soc | PASS | cycles=216，AXI 写 5 / 读 8 |
| bringup / cnn_infer / hello / kernel_board / kernel_demo / uart_test / coremark | 重建 | 全部通过 | 构建无错误 |

**复现命令**（WSL，需 license server <LICENSE_SERVER> 在线）：

```bash
cd <repo>
bash scripts/build_sw.sh test_fixes
cd sim && make soc APP=test_fixes      # 或 make core APP=test_fixes
```

---

## 6. 对已综合资产的影响评估

- 本次 RTL 改动（`rv_decoder.v` / `rv_csr.v` / `riscv_core.v`）属**规范
  符合性修正**，不改变正常指令的执行路径：
  - FENCE 修复只影响"把 funct3 当立即数"这一潜伏路径，现有程序无触发；
  - mstatus 掩码收紧只影响"软件写 bit12"这一潜伏路径，现有程序无触发。
- **板卡已验证资产（kernel_board.bit / cnn_infer.bit）无需重新烧写**：
  两者均不写 mstatus bit12、不依赖 FENCE 立即数语义。
- 若后续重新综合，建议以本次提交为基线重跑 Fmax 扫描确认时序无回归
  （改动仅为译码分支与常量，预计影响可忽略）。

---

## 7. 提交信息

```
96f74df fix(core): 修复 FENCE 立即数与 mstatus 写掩码两处规范缺口，新增 test_fixes 回归
```

涉及文件：

```
rtl/core/rv_decoder.v   |   8 +-    FENCE 立即数独立分支
rtl/core/rv_csr.v       |  11 +-    mstatus 掩码 0x1888 -> 0x0888 + 仲裁注释
rtl/core/riscv_core.v   |  17 ++-   分支条件表 / wb_load_ext 注释澄清
sw/apps/test_fixes.S    | 209 +++   新增 5 组回归测试
```

## 相关文档

- `docs/kernel_delay_volatile_bug.md`：同类"潜伏缺陷 + 回归测试"案例（`-O2` 优化死锁）
- `docs/mini_kernel.md`：内核设计与踩坑记录
- `docs/PLAN.md`：工程主文档（阶段状态与遗留问题）