#!/bin/bash
# Vivado 综合脚本：先构建程序并把 prog.hex 放到工作目录，
# 因为 rv_bram_dp 用相对路径 $readmemh("prog.hex") 做 BRAM 预载。
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH

ROOT=$HOME/projects/riscv-soc-z7020
APP=${1:-hello}

cd "$ROOT" || exit 1
bash scripts/build_sw.sh "$APP" > /tmp/build_sw.log 2>&1 || { tail -5 /tmp/build_sw.log; exit 1; }

cp "$ROOT/out/${APP}.hex" /tmp/prog.hex
cd /tmp || exit 1

vivado -mode batch -nojournal -nolog -source "$ROOT/fpga/tcl/synth_smoke.tcl" 2>&1 | grep -iE "^ERROR|CRITICAL WARNING|Synthesis finished|RAMB36_COUNT|BRAM_INIT|PROG_FIRST8|SYNTH_DONE"
echo "DONE"
