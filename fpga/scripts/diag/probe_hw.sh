#!/bin/bash
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:/usr/local/bin:/usr/bin:/bin
cd /tmp || exit 1
vivado -mode batch -nojournal -nolog -source $HOME/projects/riscv-soc-z7020/fpga/tcl/probe_hw.tcl 2>&1 | tail -25
