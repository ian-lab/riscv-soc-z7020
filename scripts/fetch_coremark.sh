#!/bin/bash
# 取 CoreMark 官方源码并铺进 sw/coremark/
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
ROOT=$HOME/projects/riscv-soc-z7020
TMP=/tmp/cm_fetch
mkdir -p "$TMP"

if [ ! -f "$TMP/master.tar.gz" ]; then
    timeout 120 curl -sSL --ssl-no-revoke \
        https://github.com/eembc/coremark/archive/refs/heads/main.tar.gz \
        -o "$TMP/master.tar.gz" || \
    timeout 120 curl -sSLk \
        https://codeload.github.com/eembc/coremark/tar.gz/refs/heads/main \
        -o "$TMP/master.tar.gz"
fi

ls -l "$TMP/master.tar.gz"
rm -rf "$TMP/src"
mkdir -p "$TMP/src"
tar -xzf "$TMP/master.tar.gz" -C "$TMP/src" --strip-components=1
echo "=== listing ==="
ls -1 "$TMP/src"
echo "=== sizes ==="
ls -l "$TMP/src/core_list_join.c" "$TMP/src/core_main.c" "$TMP/src/coremark.h" \
      "$TMP/src/core_matrix.c" "$TMP/src/core_state.c" "$TMP/src/core_util.c" 2>/dev/null
