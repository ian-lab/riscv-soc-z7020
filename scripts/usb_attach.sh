#!/bin/bash
#=============================================================================
# usb_attach.sh - 把板载 USB-JTAG 从 Windows 直通进 WSL
#   用法（需要 root）: sudo bash scripts/usb_attach.sh [busid]
#   不给 busid 时自动在远端列表里找 0403:6014
#=============================================================================
set -u
USBIP=$HOME<USBIP_ROOT>/sbin/usbip
BUSID="${1:-}"

if [ "$(id -u)" != "0" ]; then
    echo "请用 sudo 运行：sudo bash $0 [busid]"; exit 1
fi

echo "=== 1. 加载 vhci-hcd ==="
modprobe vhci-hcd && echo "  vhci-hcd OK" || { echo "  modprobe 失败"; exit 1; }

echo "=== 2. 把 usbip 装进系统 PATH ==="
install -m 755 "$USBIP" /usr/local/bin/usbip
mkdir -p /usr/local/lib
ln -sf $HOME<USBIP_ROOT>/lib/libusbip.so.0 /usr/local/lib/libusbip.so.0
echo "/usr/local/lib" > /etc/ld.so.conf.d/usbip-local.conf
ldconfig
echo "  $(command -v usbip)"

echo "=== 3. 定位 Windows 主机 ==="
GW=$(ip route show default | awk '{print $3; exit}')
echo "  gateway = $GW"

echo "=== 4. 远端导出的设备 ==="
LIST=$("$USBIP" list -r "$GW" 2>&1)
echo "$LIST" | sed 's/^/  /'

if [ -z "$BUSID" ]; then
    BUSID=$(echo "$LIST" | grep -i '0403:6014' | head -1 | sed 's/^[[:space:]]*//' | cut -d: -f1)
fi

if [ -z "$BUSID" ]; then
    echo "  !! 没找到 0403:6014 —— 请确认已在 Windows 侧执行 usbipd bind"
    exit 2
fi
echo "  使用 busid = $BUSID"

echo "=== 5. attach ==="
"$USBIP" attach -r "$GW" -b "$BUSID" 2>&1 | sed 's/^/  /'

echo "=== 6. 放开设备权限（给非 root 的 Vivado/openFPGALoader 用） ==="
cat > /etc/udev/rules.d/99-digilent-jtag.rules <<'EOF'
# Digilent 兼容 JTAG（MicroZus 板载 FT232HL）
SUBSYSTEM=="usb", ATTR{idVendor}=="0403", ATTR{idProduct}=="6014", MODE="0666"
EOF
udevadm control --reload-rules 2>/dev/null || true
udevadm trigger --subsystem-match=usb 2>/dev/null || true
sleep 1
chmod -R 666 /dev/bus/usb/*/* 2>/dev/null || true

echo "=== 7. 结果 ==="
"$USBIP" port 2>&1 | sed 's/^/  /'
echo "  --- lsusb ---"
lsusb 2>/dev/null | sed 's/^/  /'
