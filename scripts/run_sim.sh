#!/bin/bash
# 统一仿真入口：清理外溢环境 -> source EDA -> 跑目标
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
source $HOME/.eda_env.sh >/dev/null 2>&1
cd $HOME/projects/riscv-soc-z7020/sim
make "$@"
