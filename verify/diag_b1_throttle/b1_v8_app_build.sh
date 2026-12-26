#!/bin/bash
#=============================================================================
# Build v8 mb_handshake app (infinite-wait diag mode) via standard recipe.
# staging source -> repo sw/apps/ -> scripts/build_sw.sh mb_handshake ->
# extract out/mb_handshake.hex -> workspace a3_sw/mb_handshake_v8.hex ->
# restore committed repo file. NON-LOGIN bash only.
#=============================================================================
ST=<WORKSPACE>/verify/staging
WS=<WORKSPACE>
REPO=$HOME/projects/riscv-soc-z7020

cp "$ST/mb_handshake.c" "$REPO/sw/apps/mb_handshake.c" || { echo CP_FAILED; exit 1; }
cd "$REPO" || exit 1
bash scripts/build_sw.sh mb_handshake 2>&1 | tail -12 || { echo BUILD_SW_FAILED; exit 1; }

HEX=./out/mb_handshake.hex
if [ ! -f "$HEX" ]; then echo HEX_NOT_FOUND; exit 1; fi
cp "$HEX" "$WS/a3_sw/mb_handshake_v8.hex" || { echo HEX_COPY_FAILED; exit 1; }
ls -la "$WS/a3_sw/mb_handshake_v8.hex"
md5sum "$WS/a3_sw/mb_handshake_v8.hex"

git checkout -- sw/apps/mb_handshake.c || { echo RESTORE_FAILED; exit 1; }
git status --short
echo V8_APP_BUILD_DONE