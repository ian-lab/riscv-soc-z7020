#!/bin/bash
# 构建裸机程序
#   - 若存在 sw/apps/<app>.c 或 sw/apps/<app>.srcs，走 C 路径（crt0 + lib + 应用源）
#   - 否则把 sw/apps/<app>.S 当单文件汇编程序
#   - <app>.srcs 为附加源文件清单（每行一个相对仓库根目录的路径），
#     用于 CoreMark 这类多文件工程
# 用法: build_sw.sh <app_name> [make 变量...]
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH

ROOT=$(cd "$(dirname "$0")/.." && pwd)
TC=$HOME/toolchains/xpack-riscv-none-elf-gcc-15.2.0-1/bin
P=${TC}/riscv-none-elf-

APP=${1:-hello}
shift || true
OUT=${ROOT}/out
mkdir -p "${OUT}"

INCDIRS="-I${ROOT}/sw/lib"

if [ -f "${ROOT}/sw/apps/${APP}.c" ] || [ -f "${ROOT}/sw/apps/${APP}.srcs" ]; then
    SRCS="${ROOT}/sw/boot/crt0.S
          ${ROOT}/sw/lib/uart.c
          ${ROOT}/sw/lib/printf.c
          ${ROOT}/sw/lib/string.c
          ${ROOT}/sw/lib/trap.c"

    if [ -f "${ROOT}/sw/apps/${APP}.c" ]; then
        SRCS="${SRCS}
              ${ROOT}/sw/apps/${APP}.c"
    fi

    if [ -f "${ROOT}/sw/apps/${APP}.srcs" ]; then
        while read -r line; do
            # 跳过空行与注释
            case "$line" in
                ''|'#'*) continue ;;
            esac
            SRCS="${SRCS}
                  ${ROOT}/${line}"
            INCDIRS="${INCDIRS} -I$(dirname "${ROOT}/${line}")"
        done < "${ROOT}/sw/apps/${APP}.srcs"
    fi
else
    SRCS="${ROOT}/sw/apps/${APP}.S"
fi

# shellcheck disable=SC2086
"${P}gcc" -march=rv32im_zicsr -mabi=ilp32 \
          -ffreestanding -fno-builtin -O2 -g \
          -nostdlib -nostartfiles \
          ${INCDIRS} "$@" \
          -T "${ROOT}/sw/boot/link.ld" \
          -o "${OUT}/${APP}.elf" ${SRCS} \
          -lgcc

"${P}objdump" -d "${OUT}/${APP}.elf" > "${OUT}/${APP}.dump"
"${P}objcopy" -O binary "${OUT}/${APP}.elf" "${OUT}/${APP}.bin"
python3 "${ROOT}/scripts/bin2hex.py" "${OUT}/${APP}.bin" "${OUT}/${APP}.hex" 16384

echo "[sw] ${APP}:"
"${P}size" "${OUT}/${APP}.elf"
