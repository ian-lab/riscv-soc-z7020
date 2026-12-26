#!/bin/bash
# 测 CoreMark 的 IPC：剖析窗口由程序自己开/关，只统计计时区间内的退休指令
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020
ITER=${1:-1}
cd "$ROOT" || exit 1
bash scripts/run_sim.sh soc APP=coremark BUILDARGS="-DITERATIONS=$ITER" \
     SIMARGS="+timeout_ns=400000000" > /tmp/cm_ipc.log 2>&1
echo "=== 结果 ==="
grep -E "RESULT|PROFILE|统计" /tmp/cm_ipc.log
echo "=== CoreMark 关键行 ==="
sed -n '/---- UART 输出/,/---- UART 结束/p' /tmp/cm_ipc.log | \
    grep -E "Total ticks|Iterations|Iterations/Sec|crcfinal|CoreMark 1.0"
