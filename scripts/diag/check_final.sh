#!/usr/bin/env bash
# 一次性校验：README 引用的脚本是否都在
cd $HOME/projects/riscv-soc-z7020 || exit 1
files="
scripts/run_sim.sh
scripts/regress.sh
scripts/run_coremark.sh
scripts/coremark_ipc.sh
fpga/scripts/vivado_smoke.sh
fpga/scripts/vivado_impl.sh
fpga/scripts/vivado_fmax.sh
fpga/scripts/xsct_program.sh
fpga/scripts/jtag_console.sh
"
for f in $files; do
    if [ -f "$f" ]; then echo "OK   $f"; else echo "MISS $f"; fi
done
