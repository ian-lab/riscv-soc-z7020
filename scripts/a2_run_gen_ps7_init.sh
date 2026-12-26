#!/bin/bash
# A2-4: 生成 ps7_init（Vivado 批处理）
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH
ROOT=$HOME/projects/riscv-soc-z7020
cd $HOME || exit 1
vivado -mode batch -nojournal -nolog -source "$ROOT/scripts/a2_gen_ps7_init.tcl" 2>&1 | grep -iE "PS7_INIT|GENERATE_TARGET|FOUND|COPIED|BD sizes|BD mismatch|ERROR|CRITICAL|FAIL"