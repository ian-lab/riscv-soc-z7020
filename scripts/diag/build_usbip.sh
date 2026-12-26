#!/bin/bash
# 编译并安装 usbip 客户端到 ~<USBIP_ROOT>（不需要 root）
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
W=$HOME/build/usbip-src
PREFIX=$HOME<USBIP_ROOT>

cd "$W"
if [ -d tools/usbip ]; then S=$W<USBIP_ROOT>
elif [ -d tools/usb/usbip ]; then S=$W/tools/usb/usbip
else echo "找不到源码目录"; ls -R "$W/tools" | head -20; exit 1; fi
echo "SRC=$S"
cd "$S"

echo "=== autogen ==="
if [ -x ./autogen.sh ]; then ./autogen.sh; else autoreconf -i; fi 2>&1 | tail -5

echo "=== configure ==="
./configure --prefix="$PREFIX" --with-usbids-dir=/usr/share/hwdata 2>&1 | tail -12

echo "=== make ==="
make -j4 2>&1 | tail -15

echo "=== install ==="
make install 2>&1 | tail -8

echo "=== 结果 ==="
ls -l "$PREFIX/sbin" "$PREFIX/bin" 2>/dev/null
