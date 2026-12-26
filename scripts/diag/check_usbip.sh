#!/bin/bash
# 验证本地编译的 usbip 可用性
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
U=$HOME<USBIP_ROOT>/sbin/usbip
echo "=== 依赖 ==="
ldd "$U" | grep -E "not found|usbip|udev" || echo "依赖齐全"
echo "=== 版本 ==="
"$U" version 2>&1 | head -3
echo "=== 帮助 ==="
"$U" --help 2>&1 | head -12
echo "=== vhci 模块是否可加载 ==="
lsmod | grep -c vhci || true
ls /sys/devices/platform/vhci_hcd.0 2>/dev/null | head -5 || echo "vhci 未加载（需 root modprobe）"
