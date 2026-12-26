#!/bin/bash
# 把 CoreMark 官方算法文件原样铺进 sw/coremark/（不含 barebones 的 portme，移植层我们自己写）
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020
SRC=/tmp/cm_fetch/src
DST="$ROOT/sw/coremark"
mkdir -p "$DST"

for f in coremark.h core_main.c core_list_join.c core_matrix.c core_state.c \
         core_util.c LICENSE.md README.md; do
    cp -f "$SRC/$f" "$DST/$f"
done

echo "=== copied ==="
ls -l "$DST"
echo "=== md5 ==="
cd "$DST" && md5sum coremark.h core_main.c core_list_join.c core_matrix.c core_state.c
