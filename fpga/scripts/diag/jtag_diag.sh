#!/bin/bash
# 诊断 JTAG 目标枚举问题
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin
echo "=== 残留 hw_server ==="
pgrep -a hw_server || echo "无"
echo "=== 尝试清理 ==="
pkill -f hw_server && echo "已结束" || echo "无需清理"
sleep 1
echo "=== 重新枚举 ==="
cd /tmp || exit 1
timeout 120 xsdb $HOME/projects/riscv-soc-z7020/fpga/tcl/xsct_probe.tcl 2>&1 | tail -12
