#!/bin/bash
# 找可用的烧写入口：xsct / xsc / hw_server / Xvfb
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
echo "=== Xilinx SDK ==="
ls -d $HOME/Xilinx/SDK/*/bin 2>/dev/null || echo "无 SDK"
for t in xsct xsc bootgen; do
    p=$(ls $HOME/Xilinx/SDK/*/bin/$t 2>/dev/null | head -1)
    printf "%-10s %s\n" "$t" "${p:--- 无}"
done
echo "=== hw_server ==="
ls -l $HOME/Xilinx/Vivado/2018.3/bin/hw_server 2>/dev/null
ls -l $HOME/Xilinx/Vivado/2018.3/lib/lnx64.o/hw_server 2>/dev/null
echo "=== Displays / Xvfb ==="
echo "DISPLAY=${DISPLAY:-(空)}"
command -v Xvfb || echo "无 Xvfb"
command -v xvfb-run || echo "无 xvfb-run"
echo "=== Vivado 里的 Digilent 驱动 ==="
find $HOME/Xilinx/Vivado/2018.3 -maxdepth 4 -iname "*digilent*" 2>/dev/null | head -5
