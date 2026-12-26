#!/bin/bash
# 查 usbip 客户端的可行来源 + 本地编译条件
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
R="--disablerepo=vscode"
echo "=== 全仓库搜索 usbip ==="
dnf -q $R search usbip 2>&1 | head -12
echo "=== repoquery *usbip* ==="
if command -v dnf >/dev/null; then dnf -q $R repoquery --available '*usbip*' 2>&1 | head -12; fi
echo "=== 编译工具 ==="
for t in gcc make autoconf automake libtool pkg-config; do
    printf "%-12s " "$t"; command -v $t || echo "-- 无"
done
echo "=== 头文件 ==="
ls /usr/include/systemd/sd-*.h 2>/dev/null | head -3 || echo "无 systemd-devel 头文件"
rpm -q systemd-devel 2>/dev/null || echo "systemd-devel 未装"
