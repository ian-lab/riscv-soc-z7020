# fpga/bd — BD 快照目录（已清理）

本目录原存 `design_1.bd`（A2 时代快照，axi_conv_0 配置与实建硬件不符），经
2026-12-13 全量 review（F2）确认为**未参与构建的陈旧快照**并移除，兑现
docs/gp0_mailbox_protocol.md §2「C3 提交准备时需清理或显式标注」的承诺。

**真实谱系**（实际被 a2_rebuild/a2_bd.xpr 消费的 BD）：
工作区 `_archive/legacy_dirs/bd_import_ext/design_1.bd`
（gp0_conv_0：SI=AXI3 / ID_WIDTH=12 / TRANSLATION_MODE=2；
XPR L208 `$PPRDIR/../bd_import_ext/design_1.bd`）。
历史版本可用 `git log --follow -- fpga/bd/design_1.bd` 找回。

**影响面**：scripts/a2_gen_ps7_init.tcl 的 bdrepo 变量原指向本文件——该脚本属
A2 时代工具，如需复用必须先重指真实谱系 BD（见脚本头部警示注释）。
