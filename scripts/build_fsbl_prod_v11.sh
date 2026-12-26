#!/bin/bash
#=============================================================================
# build_fsbl_prod_v11.sh - 生产 FSBL（v11 lineage）构建配方【入库基线】
#
# 谱系：fpga/ps7_init_a2new_v11lineage/ —— main.c 与 scripts/a2_fsbl_main.c
#       逐字节一致（含魔数 0x600DCAFE -> 物理 0x100000F0 写入），ps7_init 为
#       v11 lineage 配置，lscript.ld/xil_io.h 自足（无 /tmp 依赖）。
# 与取证变体的关系：verify/diag_b1_throttle/b1_build_fsbl_v11.sh 在本谱系上叠加
#       per-chunk SLCR 采样 patch 产出 fsbl_ready_v11.elf（仅诊断，不进验收）。
# 本脚本产出未打 patch 的生产基线 ELF。下一阶段「生产 FSBL 并入 READY 广播」
#       应基于本谱系 main.c 修改并沿用本编译口径；替换生产 ELF（workspace
#       a2_win_files/fsbl_v11.elf）必须走独立板级验收（台账 §10 前置清单）。
#
# 用法：bash scripts/build_fsbl_prod_v11.sh   （非登录 shell；OUT=... 覆盖输出目录）
# 输出：${OUT:-/tmp/fsbl_prod_build}/fsbl_prod_v11.elf
#=============================================================================
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
REPO=$(cd "$(dirname "$0")/.." && pwd)
LIN="$REPO/fpga/ps7_init_a2new_v11lineage"
GCCBIN=$HOME/Xilinx/SDK/2018.3/gnu/aarch32/lin/gcc-arm-none-eabi/bin
OUT=${OUT:-/tmp/fsbl_prod_build}

rm -rf "$OUT" && mkdir -p "$OUT" || { echo MKDIR_FAILED; exit 1; }
cp "$LIN/main.c" "$LIN/lscript.ld" "$LIN/ps7_init.c" "$LIN/ps7_init.h" "$LIN/xil_io.h" "$OUT/" \
    || { echo COPY_FAILED; exit 1; }

cd "$OUT" || exit 1
"$GCCBIN/arm-none-eabi-gcc" -mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=soft \
    -O2 -g -Wall -nostartfiles -nostdlib \
    -Wl,-T,lscript.ld,-e,main,-n \
    -o fsbl_prod_v11.elf main.c ps7_init.c || { echo FSBL_BUILD_FAILED; exit 1; }

echo ---NM_GLOBALS---
"$GCCBIN/arm-none-eabi-nm" fsbl_prod_v11.elf > nm_out.txt
grep -E ' (g_result|g_errs|g_phase)$' nm_out.txt || { echo SYMBOL_CHECK_FAILED; exit 1; }
ls -la fsbl_prod_v11.elf
echo FSBL_PROD_V11_BUILT
