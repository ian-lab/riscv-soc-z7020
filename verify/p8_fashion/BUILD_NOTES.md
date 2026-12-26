# P8 Fashion-MNIST 板级验收配方（verify/p8_fashion/）

## 资产
- 固件 hex：workspace a3_sw/p8_fashion.hex，md5 ba93775574165fa53dc246683332e53c（147,456 B）
  - 来源：sw/apps/cnn_uart_recog.c -DFASHION_MODEL（fashion 权重 blob 9200 B＋内置向量，labels 9,2,1,1,1,4,6,5,7,4）
- bit：workspace p8_fashion.bit，md5 D5A4751878C83AD9971692A1E35EF291（4,045,676 B）
  - 构建命令（工作区侧）：cmd /c "set HEXNAME=p8_fashion.hex&& set BITNAME=p8_fashion.bit&& set FASHION_BUILD=1&& <VIVADO_ROOT>\bin\vivado.bat -mode batch -source build_scripts/a3_coremark_build.tcl -log build_scripts/p8_fashion_fix_build.log -nojournal"
  - FASHION_BUILD env-gate 向 sources_1 verilog_define 与 synth_1/design_1_soc_0_0_synth_1 STEPS.SYNTH_DESIGN.ARGS.MORE OPTIONS 注入 -verilog_define FASHION_MODEL=1；
    硬校验：OOC runme.log 与顶层 synth 命令均须含该 define 再进下一步
  - 旧缺陷版归档：_archive/bits/p8_fashion_shc2bug.bit（md5 99CE5E4D51455B25224CB7C8974AFED1，SH_C2=9 误调校致 T9 错判）
- PS 侧：a2_win_files/fsbl_v11.elf（DDR 校准＋魔数门控 0x600DCAFE）

## 验收编排
- 命令：powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\p8_board_accept.ps1（工作区侧；本目录 p8_board_accept.ps1 为镜像）
- 前置：<COM_PORT> 空闲（浏览器 Web Serial 占用会 PORT_OPEN_FAIL）；hw_server 新鲜实例（节流台账纪律）
- 每跑判定：banner（P8 FASHION CNN RECOG / WT_CNT=9200/9200 / READY:）＋自测 10/10 SELFTEST_PASS；抽样命中率诚实记录（计划 §5 不设阈值）
- 本次 PASS 轮：RUN1/RUN2 自测 10/10 ×2 跑、抽样 14/20 两轮逐图一致 → PASS_ALL_RUNS
  证据源：workspace evidence/p8_fashion_20261213_233020/（本目录含 summary/自测/抽样/UART 日志镜像）

## 工具链修复记录
- cnn_uart_send.ps1 参数绑定 bug：[int[]]$ExpectLabels 直索引对逗号分隔字符串失效 → 改 [string]＋Split(',') 解析＋count≠10 throw
  （本目录 cnn_uart_send.ps1 镜像为修复后版本）
