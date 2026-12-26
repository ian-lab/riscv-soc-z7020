# B2 上板验收中断事故记录 —— PS 侧 DAP 卡死（JTAG 链部分功能）

日期：2026-12-13（Asia/Shanghai），中断窗口约 15:09 起
阶段：B2 生产 FSBL READY 广播板级验收（台账 §10 工作包）Phase 2
状态：**阻塞，待物理断电重启板卡（用户操作）**；软件恢复手段已穷尽

## 时间线与现象
1. Run 1（约 15:07）：载波误选 a3_cache_maint800.bit（P3-1 时代 commit 9338890，
   早于 P4 mailbox 硬件）。FSBL v12 尾部逻辑正确执行至首次 GP0 访问处冻结：
   result=0 errs=0 phase=3 soc_start=1 step=2 chunk=0xC rb_*=FFFFFFFF
   seq_sent=0 bc=0（AXI 无响应挂死）。结论：选错载波（代理失误），非 RTL/FSBL
   缺陷；同时暴露旧取证 tcl `$got(want$want)` 数组引用 bug（重写版已修复）。
2. Run 2（约 15:09）：冷启动 rst -system 成功 -> `fpga -f a3_cache_maint800.bit`
   下载至 100% 但 DONE 引脚未拉高 -> FPGA_FAIL（自然发生，先于 hw_server 击杀序列）。
3. 此后所有枚举：`1 DAP (JTAG port open error. AP transaction error,
   DAP status 30000021)` + `2 xc7z020`。PL 在位，PS 侧调试 AP 无响应，APU 不枚举。

## 软件恢复尝试（全部无效或仅部分有效）
| # | 手段 | 结果 |
|---|------|------|
| 1 | hw_server 击杀重启（新实例 PID 18152 @15:20:55，监听 3121） | 仍 NO_APU |
| 2 | b2_jtag_recover.tcl：重连循环 x2 + rst -system + 降频尝试 | DAP 状态不变；rst/freq 因未显式选目标报 Invalid target |
| 3 | USB/PnP 层排查 | FTDI JTAG 适配器（VID_0403&PID_6014）与 CH340（<COM_PORT>）均在位 Status=OK；近 3 小时无 USB 移除事件 -> 主机侧链路稳定 |
| 4 | b2_jtag_recover2.tcl：显式 filter 选目标 | 选中 DAP 后 rst -system 仍 AP transaction error 30000021；jtags 刷新+重连循环无效 |
| 5 | PL 重配置诊断（recover2 step 3） | mb_handshake_demo.bit 下载 100%，FPGA_PROG_OK（DONE 检查通过）-> PL 配置通路当前健康；Run 2 的 DONE 失败为瞬时或与同一事件相关 |
| 终 | APU_ENUMERATED2=0（POST_FPGA 后仍无 APU） | PS 域卡死持续 |

## 判断
- 卡死位置在 PS 调试 AP 级（非 JTAG 物理层 / PL TAP）；软件手段（连接重建、
  换服务器实例、显式选目标、链刷新、PL 重配置）已穷尽。
- 疑似 Run 2 配置失败事件伴随的 PS 域异常锁死了调试逻辑；JTAG 线供电场景下
  配置浪涌致电压跌落为待检验假设（本次 mb_handshake_demo.bit 重配置成功，
  该假设未被支持也未被排除）。
- 项目规约：JTAG 线给板供电，禁止拔线实验 -> **需物理断电重启（用户操作）**：
  断开板卡供电 >=10 s 后重新上电；如板有外接电源输入，建议改用外接供电复跑。

## 板卡恢复后的复跑预案（预检已完成）
1. 枚举预检：verify/jtag_sanity.tcl 应出现 APU/Cortex-A9 目标。
2. 编排：scripts/b2_board_accept.ps1 -Runs 3（自带 hw_server 新鲜度重启、
   capture-first；每跑三重证据：UART HS 标记 + 墙钟 settle delta>=6 s /
   GP0 force probe PS_SIDE_SEES_BROADCAST_EXACT / OCM 取证
   B2_V12_FORENSICS_PASS 含 CORE_ACKED）。
3. 资产核验（本段复核）：BIT=_archive/bits/mb_handshake_demo.bit
   MD5=F84E3B4CEC0665684F5C34F8F46236B5；ELF=verify/staging/b2_ready_build_v12/
   fsbl_ready_v12.elf MD5=B08049182D19B83F2262D379F79779F6。
4. 取证 tcl 复审结论：括号平衡、守卫完整、进度标记先于判定环发射、
   BC_DONE/B2_V12_FORENSICS_PASS 与编排 grep 一致；hexparsed 与实际 mrd
   输出格式（`ADDR: VALUE`，见 run1_forensics.txt）匹配；四条 UART 判定串
   对照 sw/apps/mb_handshake.c 源码语义逐条核实（HS:MAGIC_OK /
   HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1 /
   HS:ACK seq_r=00000001 pay=41434B31 status=00000000 OK / HS:DONE）。

## 关联文件
- 失败现场：本目录 run1_* / run2_*
- 恢复脚本：本目录 b2_jtag_recover.tcl、b2_jtag_recover2.tcl（自 .workbuddy/tmp 移入归档）
  （输出存会话记录）