#!/bin/bash
# 检查 usbip / usbutils 是否可从当前仓库安装（不实际安装）
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
echo "=== 已启用的仓库 ==="
dnf -q repolist 2>/dev/null | head -12
echo "=== usbip ==="
dnf -q --assumeno info usbip 2>&1 | head -12
echo "=== usbutils ==="
dnf -q --assumeno info usbutils 2>&1 | head -12
echo "=== EPEL ==="
rpm -q epel-release 2>/dev/null || echo "epel-release 未安装"
