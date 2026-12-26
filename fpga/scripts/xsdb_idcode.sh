#!/bin/bash
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin
cd /tmp || exit 1
timeout 120 xsdb $HOME/projects/riscv-soc-z7020/fpga/tcl/xsdb_idcode.tcl 2>&1 | tail -20
