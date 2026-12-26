#!/bin/bash
# 检查 tcl/脚本之间的引用关系，判断哪些是死文件
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
cd $HOME/projects/riscv-soc-z7020 || exit 1

for f in smoke.tcl synth_smoke.tcl jtag_scan.tcl program.tcl xsdb_probe3.tcl \
         vivado_jtag.sh jtag_rate.tcl xsdb_idcode.tcl xsct_program.tcl jtag_console.tcl; do
    refs=$(grep -rl -- "$f" --include=*.sh --include=*.tcl --include=*.md . 2>/dev/null \
           | grep -v "/diag/" | grep -v "sim/build" | grep -v "/$f$" | tr '\n' ' ')
    printf "%-20s <- %s\n" "$f" "${refs:-（无引用）}"
done
