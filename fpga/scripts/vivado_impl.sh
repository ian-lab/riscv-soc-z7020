#!/bin/bash
# 完整实现流程：构建程序 -> 放置 prog.hex -> Vivado 综合/布局布线/比特流
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/Vivado/2018.3/bin:$PATH

ROOT=$HOME/projects/riscv-soc-z7020
APP=${1:-hello}
APP_ARGS=${2:-}          # 额外编译参数，如 -DITERATIONS=700

cd "$ROOT" || exit 1
# shellcheck disable=SC2086
bash scripts/build_sw.sh "$APP" $APP_ARGS > /tmp/build_sw.log 2>&1 || { tail -5 /tmp/build_sw.log; exit 1; }
cp "$ROOT/out/${APP}.hex" /tmp/prog.hex

cd /tmp || exit 1
vivado -mode batch -nojournal -nolog -source "$ROOT/fpga/tcl/impl.tcl" 2>&1 | tee /tmp/impl.log | \
    grep -iE "^ERROR|^CRITICAL WARNING|Synthesis finished|WNS:|BITSTREAM_WRITTEN|IMPL_DONE|Timing constraints are not met"
echo "----"
ls -lh /tmp/riscv_impl/riscv_soc.bit 2>/dev/null || echo "NO BITSTREAM"
