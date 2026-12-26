#!/bin/bash
# 频率扫描：在指定时钟周期（ns）下实现一次，报告 WNS 与最差路径
#   bash fpga/scripts/vivado_fmax.sh 15      # 15 ns = 66.7 MHz
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH

ROOT=$HOME/projects/riscv-soc-z7020
P=${1:-20}
export CLK_PERIOD="$P"
MHZ=$(awk "BEGIN{printf \"%.1f\", 1000/$P}")

cd "$ROOT" || exit 1
bash scripts/build_sw.sh hello > /tmp/build_sw.log 2>&1 || { tail -5 /tmp/build_sw.log; exit 1; }
cp "$ROOT/out/hello.hex" /tmp/prog.hex

cd /tmp || exit 1
echo "=== 目标: ${P} ns = ${MHZ} MHz ==="
vivado -mode batch -nojournal -nolog -source "$ROOT/fpga/tcl/impl.tcl" 2>&1 | tee "/tmp/impl_${P}ns.log" | \
    grep -E "CLK_PERIOD_OVERRIDE|^WNS:|CRIT_|^ERROR|Timing constraints are not met"
echo "---- 结果 ----"
W=$(grep -E "^WNS:" "/tmp/impl_${P}ns.log" | tail -1 | awk '{print $2}')
D=$(grep -E "^CRIT_DELAY:" "/tmp/impl_${P}ns.log" | tail -1 | awk '{print $2}')
echo "WNS = ${W:-无} ns   CRIT_DELAY = ${D:-无} ns   目标 = ${P} ns"
if [ -z "$W" ]; then
    echo "实现未完成（见 /tmp/impl_${P}ns.log）"
elif awk "BEGIN{exit !($W >= 0)}"; then
    echo "结论: 时序收敛 @ ${MHZ} MHz"
else
    echo "结论: 时序未收敛 @ ${MHZ} MHz"
    awk -v d="$D" 'BEGIN{printf "       由实测路径推算上限约 %.1f MHz\n", 1000/d}'
fi
