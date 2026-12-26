#!/bin/bash
# 从 kernel.org 取 tools/usb/usbip（只解压这一个目录）并查看其构建依赖
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
W=$HOME/build/usbip-src
mkdir -p "$W"
cd "$W"

URL=https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.6.87.tar.xz
if [ ! -f linux-6.6.87.tar.xz ]; then
    echo "下载 $URL ..."
    timeout 600 curl -sL --ssl-no-revoke "$URL" -o linux-6.6.87.tar.xz
fi
ls -lh linux-6.6.87.tar.xz

rm -rf tools
mkdir -p tools
echo "只解压 tools/usb/usbip ..."
tar -xJf linux-6.6.87.tar.xz --strip-components=3 -C tools \
    linux-6.6.87/tools/usb/usbip 2>/dev/null || \
tar -xJf linux-6.6.87.tar.xz -C . linux-6.6.87/tools/usb/usbip
[ -d tools/usbip ] || mv linux-6.6.87/tools/usb/usbip tools/ 2>/dev/null || true

echo "=== 目录 ==="
ls -R tools | head -40
echo "=== configure.ac ==="
cat tools/usbip/configure.ac 2>/dev/null || cat tools/usb/usbip/configure.ac 2>/dev/null
