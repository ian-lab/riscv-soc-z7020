#!/bin/bash
# A2-4: JTAG 链路探测（复用 flash_board.sh 的踩坑经验）
#   - hw_server 用 -s tcp::3212，Adept 共享段必须 >= 8
#   - 用 loader -exec rdi_xsdb 绕过 rlwrap（无 TTY 下裸 xsdb 会段错误无输出）
set -u
unset PYTHONHOME PYTHONPATH
export LD_LIBRARY_PATH=$HOME/Xilinx/SDK/2018.3/lib/lnx64.o
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin
PORT="${HW_PORT:-3212}"

echo "=== ttyUSB0 ==="
ls -la /dev/ttyUSB0 2>/dev/null || { echo "TTYUSB0_MISSING"; exit 1; }
lsusb 2>/dev/null | grep -q '0403:6014' || { echo "JTAG_NOT_VISIBLE"; exit 1; }

chmod 666 /dev/bus/usb/001/* 2>/dev/null

SEGS=0
for init_try in 1 2 3; do
    pkill -9 -x hw_server >/dev/null 2>&1
    pkill -9 -f 'lnx64.o/hw_server' >/dev/null 2>&1
    sleep 2
    rm -f /tmp/digilent-adept2-* /dev/shm/digilent-adept2-* 2>/dev/null

    setsid nohup hw_server -s tcp::$PORT > /tmp/hw_server_a2.log 2>&1 < /dev/null &
    sleep 10

    if ! pgrep -x hw_server >/dev/null; then
        echo "INIT_TRY $init_try: hw_server did not start"
        continue
    fi

    SEGS=$(ls /tmp/digilent-adept2-* 2>/dev/null | wc -l)
    echo "ADEPT_SEGMENTS: $SEGS (expect 8) [try $init_try]"
    [ "$SEGS" -ge 8 ] && break
    sleep 3
done

if [ "$SEGS" -lt 8 ]; then
    echo "PROBE_RESULT: FAIL (adept init incomplete, segments=$SEGS)"
    exit 1
fi

cat > /tmp/probe_session.tcl <<TCLEOF
connect -host 127.0.0.1 -port $PORT
set chain [jtag targets]
puts "JTAG_CHAIN: \$chain"
if {[string first "Digilent" \$chain] < 0} {
    puts "PROBE_RESULT: FAIL (JTAG cable not enumerated)"
    exit 3
}
puts "PROBE_RESULT: OK"
exit 0
TCLEOF

XSDK_BIN=$HOME/Xilinx/SDK/2018.3/bin
if [ -x "$XSDK_BIN/loader" ]; then
    XSDB_RUN="$XSDK_BIN/loader -exec rdi_xsdb"
else
    XSDB_RUN="xsdb"
fi

OUT=$(timeout 120 $XSDB_RUN /tmp/probe_session.tcl 2>&1)
echo "$OUT" | grep -aE "JTAG_CHAIN|PROBE_RESULT"
if ! echo "$OUT" | grep -qaE "JTAG_CHAIN|PROBE_RESULT"; then
    echo "XSDB_RAW_BEGIN"
    echo "$OUT" | tail -20
    echo "XSDB_RAW_END"
fi

pkill -9 -x hw_server >/dev/null 2>&1
pkill -9 -f 'lnx64.o/hw_server' >/dev/null 2>&1