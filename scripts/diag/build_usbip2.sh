#!/bin/bash
# 免 root 获取 libudev.h 并完成 usbip 编译
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
W=$HOME/build/usbip-src
PREFIX=$HOME<USBIP_ROOT>
DEPS=$HOME/build/deps
mkdir -p "$DEPS"

echo "=== 现有 libudev 运行库 ==="
ls -l /usr/lib64/libudev.so* 2>/dev/null || echo "无 libudev.so"
rpm -q systemd-libs 2>/dev/null

echo "=== 下载 systemd-devel ==="
cd "$DEPS"
rm -f systemd-devel*.rpm
if command -v dnf >/dev/null; then
    dnf -q --disablerepo=vscode download --destdir="$DEPS" systemd-devel 2>&1 | tail -3 || \
    dnf -q --disablerepo=vscode download systemd-devel 2>&1 | tail -3 || true
fi
ls -1 "$DEPS"/*.rpm 2>/dev/null || echo "dnf download 不可用"

RPM=$(ls -1 "$DEPS"/systemd-devel*.rpm 2>/dev/null | head -1)
if [ -z "$RPM" ]; then echo "拿不到 RPM，中止"; exit 1; fi

echo "=== 解出头文件与 .so 链接 ==="
rm -rf "$DEPS/extract"; mkdir -p "$DEPS/extract"
cd "$DEPS/extract"
rpm2cpio "$RPM" | cpio -idmu --quiet './usr/include/libudev.h' './usr/lib64/libudev.so' 2>/dev/null || \
rpm2cpio "$RPM" | cpio -idmu --quiet 2>/dev/null
find "$DEPS/extract" -name 'libudev*' | head

INC="$DEPS/extract/usr/include"
LIB="$DEPS/extract/usr/lib64"
[ -f "$INC/libudev.h" ] || { echo "没取到 libudev.h"; exit 1; }

echo "=== 编译 usbip ==="
cd "$W<USBIP_ROOT>"
make distclean >/dev/null 2>&1 || true
./configure --prefix="$PREFIX" --with-usbids-dir=/usr/share/hwdata \
            CPPFLAGS="-I$INC" LDFLAGS="-L$LIB" 2>&1 | tail -6
make -j4 2>&1 | tail -8
make install 2>&1 | tail -5

echo "=== 结果 ==="
find "$PREFIX" -type f -perm -u+x | head
