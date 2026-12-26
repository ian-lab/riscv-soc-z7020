#!/usr/bin/env bash
# 探测「走 PS UART1 (MIO48/49)」的可行性
echo "=== SDK / Vivado 2018.3 安装 ==="
for d in $HOME/Xilinx/SDK/2018.3 $HOME/Xilinx/Vivado/2018.3; do
    [ -d "$d" ] && echo "OK   $d" || echo "MISS $d"
done

echo ""
echo "=== standalone BSP / PS 库 ==="
find $HOME/Xilinx/SDK/2018.3 -maxdepth 5 -type d \( -name "standalone_v*" -o -name "libgen" \) 2>/dev/null | head -8

echo ""
echo "=== Zynq PS IP 核定义 ==="
find $HOME/Xilinx/Vivado/2018.3 -maxdepth 7 -type d -iname "*processing_system7*" 2>/dev/null | head -5

echo ""
echo "=== 当前工程是否有 PS IP / BD ==="
cd $HOME/projects/riscv-soc-z7020 || exit 1
find . -path ./.git -prune -o \( -name "*.xci" -o -name "*.bd" -o -name "*.xpr" \) -print | head -10
echo "(以上为空 = 纯 PL 工程，PS 未实例化)"

echo ""
echo "=== 顶层源文件 ==="
grep -n "processing_system7\|PS\|MIO" fpga/tcl/impl.tcl | head -10
echo "(无输出 = impl.tcl 未包含 PS)"

echo ""
echo "=== XDC 里 MIO48/49 有无约束 ==="
grep -ni "MIO48\|MIO49\|UART1" fpga/constrs/microzus_20.xdc | head -10
echo "(无输出 = 当前设计不驱动 PS UART)"
