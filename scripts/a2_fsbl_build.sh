#!/bin/bash
#=============================================================================
# a2_fsbl_build.sh - 构建 A2 板卡验证 FSBL
#
# 输入：
#   - fpga/ps7_init/ps7_init.c/h（A2 版本，HP0 32-bit）
#   - scripts/a2_fsbl_main.c（DDR 校准 + 读写测试）
#   - /tmp/a0_fsbl/lscript.ld（OCM 256KB 布局，复用 A0）
#
# 输出：/tmp/a2_fsbl/fsbl_a2.elf
#
# 编译命令沿用 A0 已验证参数（arm-none-eabi-gcc，OCM 链接）
#=============================================================================
set -e
ROOT=$HOME/projects/riscv-soc-z7020
TC=$HOME/Xilinx/SDK/2018.3/gnu/aarch32/lin/gcc-arm-none-eabi/bin
OUT=/tmp/a2_fsbl
mkdir -p $OUT

# 复制源文件
cp $ROOT/fpga/ps7_init/ps7_init.c $OUT/
cp $ROOT/fpga/ps7_init/ps7_init.h $OUT/
cp $ROOT/scripts/a2_fsbl_main.c $OUT/main.c
cp /tmp/a0_fsbl/lscript.ld $OUT/
cp /tmp/a0_fsbl/xil_io.h $OUT/ 2>/dev/null || true

cd $OUT

echo "=== compiling FSBL A2 ==="
$TC/arm-none-eabi-gcc -mcpu=cortex-a9 -mfpu=vfpv3 -mfloat-abi=soft \
    -O2 -g -Wall -nostartfiles -nostdlib \
    -Wl,-T,lscript.ld,-e,main,-n \
    -o fsbl_a2.elf main.c ps7_init.c

echo "=== FSBL built ==="
ls -la fsbl_a2.elf
$TC/arm-none-eabi-nm fsbl_a2.elf | grep -E "g_result|g_errs|g_phase"
echo "FSBL_BUILD_OK"