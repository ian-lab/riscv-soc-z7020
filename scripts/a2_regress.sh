#!/bin/bash
# a2_regress.sh - A2 阶段回归：DDR 单元测试 + SoC 级三件套
# 用法：bash scripts/a2_regress.sh
ROOT=$HOME/projects/riscv-soc-z7020
cd "$ROOT" || exit 1

echo "=== [1/4] DDR 单元测试（tb_ddr_path） ==="
bash scripts/a2_run_ddr_tb.sh 2>&1 | grep -E "DDR_TB RESULT" | head -2

for app in test_basic test_periph test_axierr; do
    echo "=== SoC 回归: $app ==="
    bash scripts/run_sim.sh soc APP="$app" 2>&1 | grep -E "SOC RESULT|\[mst\].*错误|Assertion" | head -3
done

echo "=== A2_REGRESS DONE ==="