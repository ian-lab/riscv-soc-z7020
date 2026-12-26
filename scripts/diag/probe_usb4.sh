#!/bin/bash
# 确认 usbip 客户端来源
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
R="--disablerepo=vscode"
echo "=== lsusb ==="
command -v lsusb && lsusb 2>&1 | head -5 || echo "lsusb 不在 PATH"
rpm -q usbutils 2>/dev/null
echo "=== usbip 包查询 ==="
dnf -q $R info usbip 2>&1 | head -16
echo "=== 提供 usbip 命令的包 ==="
dnf -q $R provides "*/bin/usbip" 2>&1 | head -12
echo "=== 已安装的 kernel-tools ==="
rpm -qa | grep -i kernel-tools || echo 无
