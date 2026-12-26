#!/bin/bash
# a2_run_ddr_tb.sh - rv_ddr_slv 单元测试（tb_ddr_path.v）
# 用途：隔离验证 DDR slave FSM 修复，不依赖 Vivado/PS7/全 SoC 环境
# 用法：bash scripts/a2_run_ddr_tb.sh
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
source $HOME/.eda_env.sh >/dev/null 2>&1

ROOT=$HOME/projects/riscv-soc-z7020
BUILD=$ROOT/sim/build_ddr

mkdir -p "$BUILD"
cd "$BUILD"

vcs -full64 -sverilog -timescale=1ns/1ps +v2k -q \
    -debug_access+all \
    "$ROOT/rtl/bus/rv_ddr_slv.v" \
    "$ROOT/tb/bus/tb_ddr_path.v" \
    -o simv_ddr -l compile_ddr.log

./simv_ddr -l run_ddr.log -no_save -suppress=ASLR_DETECTED_INFO | tee run_ddr.out

echo "---- DDR_TB 结果 ----"
grep -E "DDR_TB RESULT|FAIL|PASS|TIMEOUT" run_ddr.log || true