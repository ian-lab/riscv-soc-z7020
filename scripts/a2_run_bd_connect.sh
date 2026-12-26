#!/bin/bash
# a2_run_bd_connect.sh - 运行 A2-3 BD 构建脚本（a2_bd_connect.tcl）
# 用法：bash scripts/a2_run_bd_connect.sh
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH

ROOT=$HOME/projects/riscv-soc-z7020
cd $HOME || exit 1

vivado -mode batch -nojournal -nolog \
    -source "$ROOT/scripts/a2_bd_connect.tcl" 2>&1 | \
    grep -iE "^ERROR|CRITICAL WARNING|VALIDATE|DONE|cell created|pins made|connected|saved|a2_top"
echo "BD_CONNECT_EXIT: $?"