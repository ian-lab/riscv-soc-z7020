#!/bin/bash
#=============================================================================
# build_fsbl_ready_v12.sh - 生产 FSBL + READY 广播尾巴（v12）构建配方
#
# 谱系：fpga/ps7_init_a2new_v11lineage/（与 build_fsbl_prod_v11.sh 同口径）。
# 改动：scripts/patch_fsbl_main_ready.py 在副本上追加协议 v1（docs §5）冻结的
#       DDR_READY 广播尾巴——settle 12x5M ≈ 8.1 s @667MHz 标称 + MB_ID 读 +
#       SEQ/CMD/PAYLOAD 写读回；门 #1 魔数时序逐字节不变（插入点在其后）。
# 原件不动：补丁只作用于 $OUT 内的 main.c 副本。
# 状态：B2 阶段1静态工件；替换生产 ELF / 板级验收走台账 §10 前置清单（另会话）。
#
# 用法：bash scripts/build_fsbl_ready_v12.sh   （非登录 shell；OUT=... 覆盖输出目录）
# 输出：${OUT:-/tmp/fsbl_ready_build_v12}/fsbl_ready_v12.elf
#=============================================================================
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
REPO=$(cd "$(dirname "$0")/.." && pwd)
LIN="$REPO/fpga/ps7_init_a2new_v11lineage"
GCCBIN=$HOME/Xilinx/SDK/2018.3/gnu/aarch32/lin/gcc-arm-none-eabi/bin
OUT=${OUT:-/tmp/fsbl_ready_build_v12}

rm -rf "$OUT" && mkdir -p "$OUT" || { echo MKDIR_FAILED; exit 1; }
cp "$LIN/main.c" "$LIN/lscript.ld" "$LIN/ps7_init.c" "$LIN/ps7_init.h" "$LIN/xil_io.h" "$OUT/" \
    || { echo COPY_FAILED; exit 1; }

python3 "$REPO/scripts/patch_fsbl_main_ready.py" "$OUT/main.c" || { echo PATCH_FAILED; exit 1; }

cd "$OUT" || exit 1
"$GCCBIN/arm-none-eabi-gcc" -mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=soft \
    -O2 -g -Wall -nostartfiles -nostdlib \
    -Wl,-T,lscript.ld,-e,main,-n \
    -o fsbl_ready_v12.elf main.c ps7_init.c || { echo FSBL_BUILD_FAILED; exit 1; }

echo ---NM_GLOBALS---
"$GCCBIN/arm-none-eabi-nm" fsbl_ready_v12.elf > nm_out.txt
grep -E ' (g_result|g_errs|g_phase)$' nm_out.txt || { echo SYMBOL_CHECK_FAILED_BASE; exit 1; }
n_mb=$(grep -cE ' g_mb_(bc|seq_sent|step|chunk|rb_id|rb0|rb1|rb2)$' nm_out.txt || true)
echo "mb_symbol_count=$n_mb"
[ "$n_mb" -eq 8 ] || { echo SYMBOL_CHECK_FAILED_MB; exit 1; }
grep -E ' g_mb_' nm_out.txt

echo ---CONSTANTS---
"$GCCBIN/arm-none-eabi-objdump" -d fsbl_ready_v12.elf > dis_out.txt
n_magic=$(grep -ciE '600dcafe|0x600d' dis_out.txt || true)
n_bcast=$(grep -ciE 'c0de0100|0xc0de' dis_out.txt || true)
echo "const_hits magic=$n_magic bcast=$n_bcast"
{ [ "$n_magic" -ge 1 ] && [ "$n_bcast" -ge 1 ]; } || { echo CONST_CHECK_FAILED; exit 1; }

ls -la fsbl_ready_v12.elf
echo FSBL_READY_V12_BUILT