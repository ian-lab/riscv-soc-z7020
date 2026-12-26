#!/bin/bash
#=============================================================================
# a2_board_verify.sh - A2 板卡验证 v4（完整修复版）
#
# v4 相对 v3 的修复（全部基于实测）：
#   1. ttyUSB0 自动恢复：ftdi_sio 重载 + chmod 666（设备断连后节点消失）
#   2. kill_hwserver 用 pgrep -x 取 PID（awk $1 在 ps args 多词时会传错参数）
#   3. Tcl 序列修正：rst -cores 替代 rst -processor（APU 聚合 target 不支持）
#   4. dow FSBL 必须选单个 core（*Cortex-A9*#0*），APU 聚合 target 报
#      Code 16 Invalid context（实测 WINNER: core0+rst_cores）
#   5. FSBL 下载后需显式 con 才执行（Vector Catch 状态不跑）
#
# 流程：
#   0. 前置检查（bit/fsbl/ttyUSB0/FTDI）+ ftdi_sio 自动恢复
#   1. hw_server 启动 + Adept 8 段门禁
#   2. 烧写比特流（fpga -f）
#   3. rst -cores 停 CPU -> dow FSBL（core0）-> con -> 轮询 g_phase==3
#      读 g_result/g_errs 判 PS 侧 DDR
#   4. xsdb 预填 DDR 图案
#   5. rst -cores 停 CPU -> 提示按 E17 启动 SoC
#   6. 轮询 0x1000_0030（1=PASS）判定 PL 经 HP0 读写
#
# 用法（root 运行）：
#   wsl -d AlmaLinux-8 -u root -- bash scripts/a2_board_verify.sh [bitfile]
#=============================================================================
set -u

BIT="${1:-/tmp/a2_impl/a2_soc.bit}"
FSBL="${FSBL:-/tmp/a2_fsbl/fsbl_a2.elf}"
PORT="${HW_PORT:-3212}"
export LD_LIBRARY_PATH=$HOME/Xilinx/SDK/2018.3/lib/lnx64.o
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin

# 按 PID 精确清理 hw_server 进程树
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
[ -f "$BIT" ] || fail "bitfile not found: $BIT"
[ -f "$FSBL" ] || fail "fsbl not found: $FSBL"
ls -la "$BIT" "$FSBL"

# FTDI 设备可见性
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
[ -e /dev/ttyUSB0 ] || fail "/dev/ttyUSB0 still missing after modprobe"
chmod 666 /dev/ttyUSB0 2>/dev/null

# --- 1. 启动 hw_server + Adept 门禁 ---
SEGS=0
for init_try in 1 2 3; do
    kill_hwserver
    sleep 2
    rm -f /tmp/digilent-adept2-* /dev/shm/digilent-adept2-* 2>/dev/null

    setsid nohup hw_server -s tcp::$PORT > /tmp/hw_verify.log 2>&1 < /dev/null &
    # DPCOMM 初始化有竞态，段文件可能延迟生成：每 4 秒采样，最多等 24 秒
    for poll in 1 2 3 4 5 6; do
        sleep 4
        SEGS=$(ls /tmp/digilent-adept2-* 2>/dev/null | wc -l)
        [ "$SEGS" -ge 8 ] && break
    done

    if ! pgrep -x hw_server >/dev/null; then
        echo "INIT_TRY $init_try: hw_server did not start"
        cat /tmp/hw_verify.log 2>/dev/null
        continue
    fi

    echo "ADEPT_SEGMENTS: $SEGS (expect 8) [try $init_try]"
    [ "$SEGS" -ge 8 ] && break
    sleep 3
done

if [ "$SEGS" -lt 8 ]; then
    fail "adept init incomplete after 3 tries (segments=$SEGS)"
fi

# --- 2~6. 单会话完成全部操作 ---
cat > /tmp/verify_session.tcl <<TCLEOF
connect -host 127.0.0.1 -port $PORT

puts "=== TARGETS ==="
puts [targets]

# --- 2. 烧写比特流 ---
set chain [jtag targets]
puts "JTAG_CHAIN: \$chain"
if {[string first "Digilent" \$chain] < 0} {
    puts "VERIFY_RESULT: FAIL (JTAG cable not enumerated)"
    exit 3
}
set bit "$BIT"
set ok 0
foreach filt {{name =~ "*APU*"} {name =~ "*xc7z020*"}} {
    if {[catch {targets -set -nocase -filter \$filt} e]} {
        puts "  select fail: \$e"
        continue
    }
    puts "  target: [targets]"
    if {![catch {fpga -f \$bit} err]} { set ok 1; break }
    puts "  fpga -f fail: \$err"
}
if {!\$ok} {
    puts "VERIFY_RESULT: FAIL (fpga -f)"
    exit 1
}
puts "BIT_OK"

# --- 3. FSBL：选 core0 + rst -cores + dow + con ---
if {[catch {targets -set -nocase -filter {name =~ "*Cortex-A9*#0*"}} e]} {
    puts "CORE0_SELECT_FAIL: \$e"
    puts "VERIFY_RESULT: FAIL (core0 select)"
    exit 1
}
if {[catch {rst -cores} e]} { puts "rst_cores_fail: \$e" }
if {[catch {dow $FSBL} e]} {
    puts "DOW_FAIL: \$e"
    puts "VERIFY_RESULT: FAIL (dow fsbl)"
    exit 1
}
puts "FSBL_DOWNLOADED"
con

# 轮询 g_phase：3=测试完（死循环停留）。先 stop halt 再 mrd。
set fsbl_done 0
for {set i 0} {\$i < 30} {incr i} {
    after 1000
    catch {stop}
    if {[catch {set ph [mrd 0x2100 1]} e]} { continue }
    if {[string first "00000003" \$ph] >= 0} { set fsbl_done 1; break }
}
catch {stop}

if {!\$fsbl_done} {
    puts "VERIFY_RESULT: FAIL (fsbl phase timeout, last=[mrd 0x2100 1])"
    exit 1
}
puts "G_PHASE: [mrd 0x2100 1]"
puts "G_RESULT: [mrd 0x5a4 1]"
puts "G_ERRS: [mrd 0x5a8 1]"

# PS 侧 DDR 判定：g_result==0 且 g_errs==0
set gres [mrd 0x5a4 1]
set gerrs [mrd 0x5a8 1]
if {[string first "00000000" \$gres] < 0 || [string first "00000000" \$gerrs] < 0} {
    puts "VERIFY_RESULT: FAIL (ps_ddr: g_result=\$gres g_errs=\$gerrs)"
    exit 1
}
puts "PS_DDR_OK"

# --- 4. xsdb 预填 DDR（PL 侧 ddr_path_test 期望的图案）---
mwr 0x10000000 0xA5A5A5A5
mwr 0x10000010 0x5A5A5A5A
puts "DDR_PREFILL_DONE"
puts "DDR_CHECK_0: [mrd 0x10000000 1]"
puts "DDR_CHECK_1: [mrd 0x10000010 1]"

# --- 5. 停 CPU，提示用户按 E17 启动 SoC ---
catch {targets -set -nocase -filter {name =~ "*Cortex-A9*#0*"}}
catch {rst -cores}
puts "WAIT_KEY_E17"
puts ">>> PRESS E17 KEY NOW to start SoC <<<"

# --- 6. 轮询结果（SoC 复位后从 BRAM 0 执行，pass 原地停留）---
set pass 0
set fail_id 0xFFFFFFFF
set res "none"
for {set i 0} {\$i < 30} {incr i} {
    after 2000
    if {[catch {set res [mrd 0x10000030 1]} e]} { continue }
    set fid [mrd 0x10000034 1]
    puts "POLL_\$i RESULT: \$res FAIL_ID: \$fid"
    if {[string first "00000001" \$res] >= 0} {
        set pass 1
        break
    }
    if {[string first "00000000" \$res] >= 0} {
        if {[regexp {:\\s*([0-9A-Fa-f]{8})} \$fid -> h]} {
            set fail_id 0x\$h
        }
        break
    }
}

if {\$pass} {
    puts "VERIFY_RESULT: PASS"
} else {
    puts "VERIFY_RESULT: FAIL (soc_result=\$res fail_id=\$fail_id)"
}
exit 0
TCLEOF

XSDK_BIN=$HOME/Xilinx/SDK/2018.3/bin
if [ -x "$XSDK_BIN/loader" ]; then
    XSDB_RUN="$XSDK_BIN/loader -exec rdi_xsdb"
else
    XSDB_RUN="xsdb"
fi

OUT=$(timeout 500 $XSDB_RUN /tmp/verify_session.tcl 2>&1)
echo "$OUT" > /tmp/verify_xsdb.log
echo "$OUT" | grep -aE "JTAG_CHAIN|TARGETS|BIT_OK|FSBL_DOWNLOADED|G_PHASE|G_RESULT|G_ERRS|PS_DDR_OK|DDR_PREFILL|DDR_CHECK|WAIT_KEY_E17|PRESS E17|POLL_|VERIFY_RESULT|select fail|fpga -f fail|DOW_FAIL|rst_cores_fail|CORE0_SELECT_FAIL"
if ! echo "$OUT" | grep -qaE "JTAG_CHAIN|VERIFY_RESULT"; then
    echo "XSDB_RAW_BEGIN"
    echo "$OUT" | tail -25
    echo "XSDB_RAW_END"
fi

kill_hwserver