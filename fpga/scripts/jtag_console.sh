#!/bin/bash
# JTAG 控制台：烧写（可选）+ 取回 CPU 的 printf 输出
#   bash fpga/scripts/jtag_console.sh [秒数] [比特流]
#
# hw_server 刚启动时偶尔还没发现电缆，导致目标枚举为空。
# 这里在 shell 层整次重试，直到拿到 READ_BYTES。
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin
ROOT=$HOME/projects/riscv-soc-z7020
SECS=${1:-20}
BIT=${2:-}
cd /tmp || exit 1

if [ -n "$BIT" ]; then
    case "$BIT" in
        /*) ;;
        *)  BIT="$ROOT/$BIT" ;;
    esac
fi

for attempt in 1 2 3 4; do
    OUT=/tmp/jtag_console_$attempt.log
    if [ -n "$BIT" ]; then
        timeout 900 xsdb "$ROOT/fpga/tcl/jtag_console.tcl" "$SECS" "$BIT" > "$OUT" 2>&1
    else
        timeout 900 xsdb "$ROOT/fpga/tcl/jtag_console.tcl" "$SECS" > "$OUT" 2>&1
    fi

    if grep -a -q "^READ_BYTES:" "$OUT"; then
        grep -a -viE "^\s*$|Copyright|^\*\*|attempting to launch|hw_server application started|Use Ctrl-C|To connect to this|initializing|^\s*[0-9]+%" "$OUT"
        exit 0
    fi

    # 枚举失败：清掉残留 hw_server 再来
    pkill -f hw_server >/dev/null 2>&1
    sleep 2
done

echo "JTAG_CONSOLE_FAIL: 重试 4 次仍未成功"
tail -5 "$OUT"
exit 1
