#!/bin/bash
# 烧写比特流到 PL（经 xsct + hw_server + Digilent 电缆）
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/SDK/2018.3/bin:$HOME/Xilinx/Vivado/2018.3/bin:/usr/local/bin:/usr/bin:/bin
ROOT=$HOME/projects/riscv-soc-z7020
BIT=${1:-$ROOT/out/riscv_soc.bit}
cd /tmp || exit 1
timeout 300 xsct "$ROOT/fpga/tcl/xsct_program.tcl" "$BIT" 2>&1 | \
    grep -viE "^\s*$|Copyright|^\*\*|Building|attempting to launch" | tail -30
