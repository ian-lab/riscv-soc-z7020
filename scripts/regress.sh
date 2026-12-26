#!/bin/bash
# 全量回归：单核 / SoC / 总线健壮性 / 外设联调 / GP0 mailbox / DDR 通路
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020

run() {
    local label="$1"
    shift
    printf "%-26s " "$label"
    ( cd "$ROOT" && bash scripts/run_sim.sh "$@" 2>&1 | grep -E "RESULT|统计" | tr '\n' ' ' )
    echo ""
}

run "core"                  core
run "soc test_basic"        soc
run "soc test_axierr"       soc APP=test_axierr
run "soc test_periph"       soc APP=test_periph
run "soc hello (C)"         soc APP=hello
run "gp0 mailbox (mb)"      mb
run "ddr path (ddrpath)"    ddrpath
run "irq agg unit (irqagg)"   irqagg
run "soc irq_demo (P9)"     soc APP=irq_demo
