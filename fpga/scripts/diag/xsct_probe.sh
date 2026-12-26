#!/bin/bash
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/SDK/2018.3/bin:$HOME/Xilinx/Vivado/2018.3/bin:/usr/local/bin:/usr/bin:/bin
cd /tmp || exit 1
timeout 180 xsct $HOME/projects/riscv-soc-z7020/fpga/tcl/xsct_probe.tcl 2>&1 | tail -30
