#!/bin/bash
#=============================================================================
# flash_board.sh - 通过 usbipd + hw_server 把 .bit 烧进 MicroZus XC7Z020
#
# 用法（必须以 root 运行）:
#   wsl -d AlmaLinux-8 -u root -- bash flash_board.sh [bitfile]
#
# 设计要点（这三点是踩坑换来的，不要改）:
#   1. 只在开头清理一次，之后 hw_server 绝不重启 —— 反复 kill 会打乱 FTDI 芯片状态
#   2. Adept 共享段数量必须为 8，否则 DPCOMM 初始化失败（偶发竞态）
#   3. connect / jtag targets / fpga -f 必须在同一个 xsdb 会话内完成
#      （客户端一断开会话，hw_server 立即关闭电缆，第二次只能看到空链）
#=============================================================================
set -u

BIT="${1:-$HOME/projects/riscv-soc-z7020/out/uart_test.bit}"
PORT="${HW_PORT:-3212}"
export LD_LIBRARY_PATH=$HOME/Xilinx/SDK/2018.3/lib/lnx64.o
export PATH=$HOME/Xilinx/SDK/2018.3/bin:/usr/local/bin:/usr/bin:/bin

fail() {
    echo "FLASH_RESULT: FAIL ($1)"
    pkill -9 -x hw_server >/dev/null 2>&1
    pkill -9 -f 'lnx64.o/hw_server' >/dev/null 2>&1
    exit 1
}

# --- 0. 前置检查 ---
[ -f "$BIT" ] || fail "bitfile not found: $BIT"
if ! lsusb 2>/dev/null | grep -q '0403:6014'; then
    fail "JTAG not visible in WSL (run usbipd detach/attach first)"
fi
echo "BITFILE: $BIT ($(stat -c %s "$BIT") bytes)"

chmod 666 /dev/bus/usb/001/* 2>/dev/null

# --- 1/2/3. 清理 + 启动 + Adept 健康门禁（内部最多重试 3 次）---
# DPCOMM 初始化存在偶发竞态：成功时生成 8 个共享段，失败时只剩 1 个 0 字节文件。
# 重试只发生在"烧写开始前"，符合"扫描与烧写之间不重启 hw_server"的约束。
SEGS=0
for init_try in 1 2 3; do
    pkill -9 -x hw_server >/dev/null 2>&1
    pkill -9 -f 'lnx64.o/hw_server' >/dev/null 2>&1
    sleep 2
    rm -f /tmp/digilent-adept2-* /dev/shm/digilent-adept2-* 2>/dev/null

    setsid nohup hw_server -s tcp::$PORT > /tmp/hw_flash.log 2>&1 < /dev/null &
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
    fail "adept init incomplete after 3 tries (segments=$SEGS) -> reset usbipd device"
fi

# --- 4. 单会话完成：连接 + 扫链 + 烧写 ---
# 注意：jtag targets 有时只列出电缆、不列 xc7z020，但 fpga -f 经 APU 目标仍可成功，
#       所以门禁只要求"电缆可见"，不强制要求列出 FPGA。
cat > /tmp/flash_session.tcl <<TCLEOF
connect -host 127.0.0.1 -port $PORT
set chain [jtag targets]
puts "JTAG_CHAIN: \$chain"
if {[string first "Digilent" \$chain] < 0} {
    puts "FLASH_RESULT: FAIL (JTAG cable not enumerated)"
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
if {\$ok} {
    puts "FLASH_RESULT: OK"
} else {
    puts "FLASH_RESULT: FAIL (fpga -f)"
}
exit 0
TCLEOF

# 用底层 loader 直接调 rdi_xsdb，绕过 xsdb 脚本里的 rlwrap 包装层。
# 原因：非交互（无 TTY）环境下 rlwrap 会随机触发 Segmentation fault，
#       表现为 xsdb "无任何输出"，极易被误判为设备问题。
XSDK_BIN=$HOME/Xilinx/SDK/2018.3/bin
if [ -x "$XSDK_BIN/loader" ]; then
    XSDB_RUN="$XSDK_BIN/loader -exec rdi_xsdb"
else
    XSDB_RUN="xsdb"
fi

OUT=$(timeout 400 $XSDB_RUN /tmp/flash_session.tcl 2>&1)
echo "$OUT" > /tmp/flash_xsdb.log
echo "$OUT" | grep -aE "JTAG_CHAIN|target:|select fail|fpga -f fail|FLASH_RESULT"
if ! echo "$OUT" | grep -qaE "JTAG_CHAIN|FLASH_RESULT"; then
    echo "XSDB_RAW_BEGIN"
    echo "$OUT" | tail -20
    echo "XSDB_RAW_END"
fi

# --- 5. 收尾 ---
pkill -9 -x hw_server >/dev/null 2>&1
pkill -9 -f 'lnx64.o/hw_server' >/dev/null 2>&1

if echo "$OUT" | grep -qa "FLASH_RESULT: OK"; then
    exit 0
fi
exit 1
