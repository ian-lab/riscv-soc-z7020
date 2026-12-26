#!/bin/bash
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH
cd /tmp || exit 1
vivado -mode batch -nojournal -nolog -source $HOME/projects/riscv-soc-z7020/fpga/tcl/smoke.tcl 2>&1 | tee /tmp/smoke.log
echo "EXIT=$?"
