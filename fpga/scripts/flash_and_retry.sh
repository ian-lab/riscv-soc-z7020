#!/bin/bash
ROOT=$HOME/projects/riscv-soc-z7020
BIT=${1:-$ROOT/out/cnn_infer.bit}

echo "==== lsusb ===="
lsusb
echo "==== JTAG prepare ===="
pkill -f hw_server >/dev/null 2>&1
rm -rf /tmp/digilent-adept2-* >/dev/null 2>&1
sleep 1

echo "==== flash attempt 1 ===="
OUT=$(bash "$ROOT/fpga/scripts/flash_board.sh" "$BIT" 2>&1)
echo "$OUT"
if echo "$OUT" | grep -q "FLASH_RESULT: OK"; then
  echo "FINAL: OK (attempt 1)"
  exit 0
fi

echo "==== flash attempt 2 ===="
sleep 4
OUT2=$(bash "$ROOT/fpga/scripts/flash_board.sh" "$BIT" 2>&1)
echo "$OUT2"
if echo "$OUT2" | grep -q "FLASH_RESULT: OK"; then
  echo "FINAL: OK (attempt 2)"
  exit 0
fi

echo "FINAL: FAIL"
exit 1
