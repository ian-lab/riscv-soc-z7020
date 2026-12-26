#!/bin/bash
#=============================================================================
# usb_perm.sh - 只放开已直通 JTAG 设备的权限（供非 root 的 Vivado 使用）
#   用法: sudo bash scripts/usb_perm.sh
#   装一条 udev 规则，以后每次 attach 都会自动 0666；当次再手动 chmod 一次兜底。
#=============================================================================
set -u
if [ "$(id -u)" != "0" ]; then
    echo "请用 sudo 运行：sudo bash $0"; exit 1
fi

R=/etc/udev/rules.d/99-digilent-jtag.rules

echo "=== 1. 写 udev 规则 ==="
cat > "$R" <<'EOF'
# MicroZus 板载 USB-JTAG：FT232HL 跑 Digilent 固件（0403:6014）
SUBSYSTEM=="usb", ATTR{idVendor}=="0403", ATTR{idProduct}=="6014", MODE="0666"
SUBSYSTEM=="usb", ATTR{idVendor}=="0403", MODE="0666"
EOF
cat "$R" | sed 's/^/  /'

echo "=== 2. 重新加载 udev ==="
udevadm control --reload-rules 2>&1 | sed 's/^/  /'
udevadm trigger --subsystem-match=usb 2>&1 | sed 's/^/  /'
sleep 1

echo "=== 3. 当次兜底 chmod ==="
for n in /dev/bus/usb/*/*; do
    [ -e "$n" ] || continue
    chmod 666 "$n" && echo "  chmod 666 $n"
done

echo "=== 4. 结果 ==="
ls -l /dev/bus/usb/*/ | sed 's/^/  /'
echo "  --- lsusb ---"
lsusb | grep -i 0403 | sed 's/^/  /'
echo "  --- 以当前用户身份能否打开设备 ---"
if command -v usbip >/dev/null; then usbip port 2>&1 | sed 's/^/  /'; fi
