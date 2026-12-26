#!/bin/bash
# 仿真验证 bringup 的 GPIO 写入序列
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020
cd "$ROOT" || exit 1
bash scripts/run_sim.sh soc APP=bringup SIMARGS="+timeout_ns=6000000 +dbg" > /tmp/bringup_sim.log 2>&1
echo "=== GPIO(0x10001000) 写序列 ==="
grep "AXI WR 10001000" /tmp/bringup_sim.log | head -12
echo "=== 结果 ==="
grep -E "RESULT|统计" /tmp/bringup_sim.log
