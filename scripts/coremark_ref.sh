#!/bin/bash
# 在 x86 主机上用同一套配置编译 CoreMark 参考实现，用于比对 CRC
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
S=/tmp/cm_fetch/src
W=/tmp/cm_ref
rm -rf "$W"; mkdir -p "$W"
cp "$S"/core_*.c "$S"/coremark.h "$W"/
cp "$S"/posix/core_portme.c "$S"/posix/core_portme.h \
   "$S"/posix/core_portme_posix_overrides.h "$W"/
cd "$W"
ls -1
gcc -O2 -w \
    -DTOTAL_DATA_SIZE=2000 -DITERATIONS=1 \
    -DHAS_FLOAT=1 -DPERFORMANCE_RUN \
    -DMEM_METHOD=0 \
    -DFLAGS_STR='"-O2"' \
    -o cm_ref \
    core_main.c core_list_join.c core_matrix.c core_state.c core_util.c core_portme.c
echo "=== reference run (TOTAL_DATA_SIZE=2000, ITERATIONS=1, MEM_STATIC) ==="
./cm_ref | sed -n '1,30p'
