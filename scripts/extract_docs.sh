#!/bin/bash
# 提取 MicroZus 板卡文档为文本（一次性工具，结果存 docs/ref）
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020
REF="$ROOT/docs/ref"
SRC="<BOARD_DOC_ROOT>"
mkdir -p "$REF"

extract() {
    local in="$1"
    local out="$2"
    if [ ! -f "$in" ]; then echo "MISSING: $in"; return 1; fi
    pdftotext -layout -enc UTF-8 "$in" "$out" && echo "OK $(basename "$out") $(wc -c < "$out") bytes"
}

extract "$SRC/User_Manual/MicroZUS用户手册_Rev1.0.pdf"        "$REF/manual.txt"
extract "$SRC/Schematic/MicroZus_20170910.pdf"                 "$REF/schematic.txt"
extract "$SRC/开发教程/MicroZus_开箱测试.pdf"                   "$REF/bringup.txt"
extract "$SRC/开发教程/MicroZus_开发平台参考教程.pdf"           "$REF/tutorial.txt"
