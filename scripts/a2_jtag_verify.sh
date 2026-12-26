#!/bin/bash
#=============================================================================
# a2_jtag_verify.sh - A2 PL 侧数据通路验证驱动（任务 #41，JTAG console 版）
#
# 与 a2_board_verify.sh 的区别：
#   - 不再提示按 E17/K7（该键会清 PL 配置），改用 BSCANE2(USER1) JTAG 调试通道
#     读取 SoC 的 printf 输出判定 PASS/FAIL。
#   - SoC 复位释放后自动从 BRAM 0 执行 ddr_path_test v2，无需任何按键触发。
#
# 流程：
#   0. 前置检查（bit/fsbl/ttyUSB0/FTDI）+ ftdi_sio 自动恢复
#   1. hw_server 启动 + Adept 8 段门禁
#   2. 单会话：烧写 -> FSBL 校准(core0) -> 预填 DDR -> jtag_console 读 SoC 打印
#
# 用法（<user> 运行）：
#   bash scripts/a2_jtag_verify.sh [bitfile] [fsbl] [secs]
#=============================================================================
set -u

ROOT=$HOME/projects/riscv-soc-z7020
BIT="${1:-/tmp/a2_impl/a2_soc.bit}"
FSBL="${2:-/tmp/a2_fsbl/fsbl_a2.elf}"
SECS="${3:-20}"
PORT="${HW_PORT:-3212}"
export LD_LIBRARY_PATH=$HOME/Xilinx/SDK/2018.3/lib/lnx64.o
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin

# 按 PID 精确清理 hw_server（规避 pkill -f 匹配自身 shell 的自杀陷阱）
kill_hwserver() {
    local pids
    pids=$(pgrep -x hw_server 2>/dev/null)
    [ -n "$pids" ] && kill -9 $pids 2>/dev/null
    return 0
}

fail() {
    echo "VERIFY_RESULT: FAIL ($1)"
    kill_hwserver
    exit 1
}

# --- 0. 前置检查 ---
[ -f "$BIT" ]  || fail "bitfile not found: $BIT"
[ -f "$FSBL" ] || fail "fsbl not found: $FSBL"
ls -la "$BIT" "$FSBL"

if ! lsusb 2>/dev/null | grep -q '0403:6014'; then
    fail "JTAG not visible in WSL (run usbipd attach first)"
fi

# ttyUSB0 自动恢复（ftdi_sio 断连后节点会消失）
if [ ! -e /dev/ttyUSB0 ]; then
    echo "ttyUSB0 missing, reloading ftdi_sio..."
    modprobe -r ftdi_sio 2>/dev/null
    modprobe ftdi_sio 2>/dev/null
    sleep 2
fi
# WSL 下 modprobe 重载常无法让已断连的接口重新绑定驱动，
# 实测有效的是直接写 sysfs bind（需 root；非 root 运行时跳过，由外层处理）
if [ ! -e /dev/ttyUSB0 ]; then
    for devdir in /sys/bus/usb/devices/*/; do
        for intf in "$devdir"*:1.0; do
            [ -e "$intf" ] || continue
            echo "$(basename "$intf")" > /sys/bus/usb/drivers/ftdi_sio/bind 2>/dev/null
        done
    done
    sleep 2
fi
[ -e /dev/ttyUSB0 ] || fail "/dev/ttyUSB0 still missing after modprobe+bind"
chmod 666 /dev/ttyUSB0 2>/dev/null

# --- 1. hw_server：优先复用已存活实例，避免反复 kill/restart 竞态 ---
# 实测教训：xsdb 的 connect -host 若连不上指定端口，会静默回退到自拉默认
# 实例（3121，无电缆）-> "no targets found"。故先探测端口可用性，可用即复用。
port_alive() {
    # 用 bash /dev/tcp 探测 TCP 端口是否可连接
    (exec 3<>"/dev/tcp/127.0.0.1/$PORT") 2>/dev/null && { exec 3>&- 3<&-; return 0; }
    return 1
}

SEGS=0
REUSED=0
if port_alive && pgrep -x hw_server >/dev/null; then
    SEGS=$(ls /tmp/digilent-adept2-* 2>/dev/null | wc -l)
    if [ "$SEGS" -ge 8 ]; then
        echo "HW_SERVER_REUSE: port $PORT alive, segments=$SEGS"
        REUSED=1
    fi
fi

if [ "$REUSED" -eq 0 ]; then
    for init_try in 1 2 3; do
        kill_hwserver
        sleep 2
        rm -f /tmp/digilent-adept2-* /dev/shm/digilent-adept2-* 2>/dev/null

        setsid nohup hw_server -s tcp::$PORT > /tmp/hw_jtag_verify.log 2>&1 < /dev/null &
        for poll in 1 2 3 4 5 6; do
            sleep 4
            SEGS=$(ls /tmp/digilent-adept2-* 2>/dev/null | wc -l)
            [ "$SEGS" -ge 8 ] && break
        done

        if ! pgrep -x hw_server >/dev/null; then
            echo "INIT_TRY $init_try: hw_server did not start"
            cat /tmp/hw_jtag_verify.log 2>/dev/null
            continue
        fi

        echo "ADEPT_SEGMENTS: $SEGS (expect 8) [try $init_try]"
        [ "$SEGS" -ge 8 ] && break
        sleep 3
    done
fi

if [ "$SEGS" -lt 8 ]; then
    fail "adept init incomplete after 3 tries (segments=$SEGS)"
fi

# --- 2. 单会话验证 ---
XSDK_BIN=$HOME/Xilinx/SDK/2018.3/bin
if [ -x "$XSDK_BIN/loader" ]; then
    XSDB_RUN="$XSDK_BIN/loader -exec rdi_xsdb"
else
    XSDB_RUN="xsdb"
fi

OUT=$(timeout 600 $XSDB_RUN "$ROOT/scripts/a2_jtag_verify.tcl" "$BIT" "$FSBL" "$SECS" "$PORT" 2>&1)
echo "$OUT" > /tmp/jtag_verify_xsdb.log
echo "$OUT" | grep -aE "BIT_OK|FSBL_DOWNLOADED|G_PHASE|G_RESULT|G_ERRS|PS_DDR_OK|DDR_PREFILL|DDR_CHECK|READ_BYTES|WPTR|SCANS|DDR_PATH_TEST|VERIFY_RESULT|select fail|fpga -f fail|DOW_FAIL|rst_cores_fail|CORE0_SELECT_FAIL|PROGRAM_FAIL|SELECT_JTAG_FAIL"
if ! echo "$OUT" | grep -qaE "BIT_OK|VERIFY_RESULT"; then
    echo "XSDB_RAW_BEGIN"
    echo "$OUT" | tail -30
    echo "XSDB_RAW_END"
fi

kill_hwserver