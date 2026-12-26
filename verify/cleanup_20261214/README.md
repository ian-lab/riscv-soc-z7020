# 2026-12-14 整理验证记录

- 起始 HEAD：02deb35（P9 板级结果）。本轮只做冗余文件、权限、文档和缓存整理，不改 RTL。
- build_*.txt：四个 CNN 配置构建成功（仍有既有 RWX 段警告）。
- regression.txt：9/9 PASS；dma.txt：PASS；cnn.txt / cnn_fashion.txt：10 图 BIT-EXACT，均 PASS。
- deleted_generated.json：592 个可再生缓存文件，28,240,655 bytes。
- removed_duplicates.json：sw/lib 四份重复模型头文件，135,504 bytes，含删除前 SHA-256。
- protected_sha256.json：WSL 19 项模型/golden/hex 未变。
- protected_assets_{before,after}.csv：Windows 31 项 bit/固件/FSBL 未变。
- workspace_actions.csv / workspace_SUMMARY.txt：空目录/停止标记删除和可逆归档清单。
- 本目录新生成的验证 txt 仅去除终端行尾空白；P9 原始 UART .log 不作内容规范化。
- 不代表重新板级验收；GPIO 实体按键和 MAILBOX 板级 IRQ 触发覆盖边界见 P9 计划。
