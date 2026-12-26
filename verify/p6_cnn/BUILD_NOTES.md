# P6 CNN 加速器构建/验收配方（p6_cnn.bit）

## 资产
- bit：工作区根 `p6_cnn.bit`（md5 3E3410AA2EAA974476199A4E56AC45E8，4,045,676 B）
- 固件 hex：工作区 `a3_sw/cnn_hw_demo.hex`（md5 b5682e6a4c3f3d860091e9e5aeda77af，16,384 行全镜像）
- 载体：fsbl_v11.elf（a2_win_files/）；demo 不经 DDR，无 FSBL 魔数门控依赖
- 编排镜像：本目录 `p6_board_accept.ps1`；证据摘要/UART 日志亦在本目录

## 固件构建（WSL，非登录 bash）
```bash
bash scripts/build_sw.sh cnn_hw_demo   # text=31,784 B / bss=4
cp out/cnn_hw_demo.hex <workspace>/a3_sw/
```

## bit 构建（Windows 工作区 cwd）
前提：rv_bram_dp.v SYNTHESIS 分支指针＝a3_sw/cnn_hw_demo.hex
```powershell
$env:HEXNAME='cnn_hw_demo.hex'; $env:BITNAME='p6_cnn.bit'
<VIVADO_ROOT>\bin\vivado.bat -mode batch -source build_scripts\a3_coremark_build.tcl -log build_scripts\p6_cnn_build.log -nojournal
```
必核：READMEM_OK=1 BAD=0 ＋ IMPL_STATUS write_bitstream Complete!
本次实测：WNS=+0.654／WHS=+0.063，时序收敛；综合冒烟先行（rv_cnn 5,658 cells，wmem→BRAM，DSP 推断成功）。

## 板级验收
```powershell
powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\p6_board_accept.ps1
```
纪律：hw_server 新鲜度重启 → capture-first（<COM_PORT> 先于烧写）→ 冷启动（xsdb a3_cold_boot.tcl）→ 自适应轮询 RUN_PASS/CNN_HW_DONE → 判定解析。
判据（每跑）：WT_CNT=9200/9200；10 case 全 pred==label 且 dev<=1；CYCLES 十图完全相等＝332,446；RUN_PASS；speedup band 10..20。
验收标准：>=2 次独立跑全过 → PASS_ALL_RUNS。
结果（2026-12-13）：**PASS_ALL_RUNS（2/2）**；引擎加速比 14.15×，端到端 6.10×。

## 关键数字
- 332,446 cycles/image ≈ 6.6 ms @50MHz（TB 与板级实测完全一致；周期只依赖拓扑不依赖数据）
- 软件基线 4,706,769 cycles/image ≈ 94.1 ms（docs/cnn_mnist_fpga.md §3）
- 端到端墙钟 771,592 ticks/image：含权重灌入＋轮询＋阻塞式 UART 打印（~440K cyc/image，调试输出为主）
- logits：与板级实测 SW 黄金（cnn_mnist_fpga.md §3）100/100 逐位一致；固件运行时参考通道＝Python 参考（cnn_test.h），±1 为文档在案舍入路径差异

## 复现步骤摘要
1. WSL：build_sw.sh cnn_hw_demo → hex 拷工作区 a3_sw/
2. rv_bram_dp.v 指针改 cnn_hw_demo.hex（锚点补丁）
3. Windows：HEXNAME/BITNAME 环境变量 + a3_coremark_build.tcl → p6_cnn.bit
4. powershell p6_board_accept.ps1（Runs>=2）→ 核对 P6_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS
