#!/bin/bash
# A2-4: 板级完整实现（PS7 + a2_top），生成含 PS 配置的比特流
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH
ROOT=$HOME/projects/riscv-soc-z7020
cd $HOME || exit 1
vivado -mode batch -nojournal -nolog -source "$ROOT/fpga/tcl/a2_impl.tcl" 2>&1 | grep -iE "SYNTH_OK|SYNTH_FAIL|ROUTE_OK|ROUTE_FAIL|WNS|BITSTREAM|IMPL_DONE|BD sizes|BD mismatch|ERROR|CRITICAL|FAIL|sync_design"