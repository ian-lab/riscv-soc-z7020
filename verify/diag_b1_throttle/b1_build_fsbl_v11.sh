#!/bin/bash
#=============================================================================
# Build fsbl_ready_v11.elf (= v9 + per-chunk SLCR key sampling). LINEAGE.
# NON-LOGIN bash only. Output copied to workspace verify/.
#=============================================================================
ST=<WORKSPACE>/verify/staging
WS=<WORKSPACE>
REPO=$HOME/projects/riscv-soc-z7020
LIN="$REPO/fpga/ps7_init_a2new_v11lineage"
BD="$ST/fsbl_ready_build_v11"
GCCBIN=$HOME/Xilinx/SDK/2018.3/gnu/aarch32/lin/gcc-arm-none-eabi/bin

rm -rf "$BD" && mkdir -p "$BD" || { echo MKDIR_FAILED; exit 1; }
cp "$LIN/main.c" "$LIN/lscript.ld" "$LIN/ps7_init.c" "$LIN/ps7_init.h" "$BD/" || { echo COPY_FAILED; exit 1; }
cp /tmp/c05_diag_delay5/xil_io.h "$BD/" || { echo SHIM_COPY_FAILED; exit 1; }

python3 "$ST/b1_patch_fsbl_main_v11.py" "$BD/main.c" || { echo PATCH_FAILED; exit 1; }

cd "$BD" || exit 1
"$GCCBIN/arm-none-eabi-gcc" -mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=soft \
    -O2 -g -Wall -nostartfiles -nostdlib \
    -Wl,-T,lscript.ld,-e,main,-n \
    -o fsbl_ready_v11.elf main.c ps7_init.c || { echo FSBL_BUILD_FAILED; exit 1; }

echo ---NM_GLOBALS---
"$GCCBIN/arm-none-eabi-nm" fsbl_ready_v11.elf | grep -E 'g_mb_|g_hb_t0|g_chunk|g_pm|g_key|g_slcr|g_sctlr|g_soc_start|g_phase|g_result|g_errs' | sort
ls -la fsbl_ready_v11.elf
cp fsbl_ready_v11.elf "$WS/verify/" || { echo ELF_COPY_FAILED; exit 1; }
echo FSBL_READY_V11_BUILT