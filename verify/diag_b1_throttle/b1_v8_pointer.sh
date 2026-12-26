#!/bin/bash
# Point rv_bram_dp.v SYNTHESIS readmemh at mb_handshake_v8.hex (anchor-asserted).
F=$HOME/projects/riscv-soc-z7020/rtl/soc/rv_bram_dp.v
N=$(grep -c 'a3_sw/mb_handshake_v7.hex' "$F")
if [ "$N" != 1 ]; then echo "POINTER_ANCHOR_MISMATCH count=$N"; exit 1; fi
sed -i 's#a3_sw/mb_handshake_v7.hex#a3_sw/mb_handshake_v8.hex#' "$F" || { echo SED_FAILED; exit 1; }
M=$(grep -c 'a3_sw/mb_handshake_v8.hex' "$F")
echo "POINTER_NOW=$M"
grep -n 'readmemh' "$F" | head -3
echo POINTER_EDIT_DONE