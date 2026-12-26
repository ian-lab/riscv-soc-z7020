#!/bin/bash
# 免 root 方案：取与已装 systemd-libs(239) 同版本的 libudev.h，再编译 usbip
set -e
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
W=$HOME/build/usbip-src
PREFIX=$HOME<USBIP_ROOT>
DEPS=$HOME/build/deps
INC="$DEPS/include"
LIB="$DEPS/lib64"
mkdir -p "$INC" "$LIB"

echo "=== 取 libudev.h ==="
for u in \
  "https://raw.githubusercontent.com/systemd/systemd/v239/src/libudev/libudev.h" \
  "https://raw.githubusercontent.com/systemd/systemd/v239/src/libsystemd/sd-daemon/libudev.h" \
  "https://raw.githubusercontent.com/systemd/systemd/main/src/libudev/libudev.h" ; do
    if timeout 40 curl -sfL --ssl-no-revoke "$u" -o "$INC/libudev.h" 2>/dev/null; then
        if grep -q udev_new "$INC/libudev.h" 2>/dev/null; then
            echo "OK: $u"; break
        fi
    fi
done
head -12 "$INC/libudev.h" || { echo "头文件获取失败"; exit 1; }

echo "=== 造 dev 链接（指向已在位的运行库） ==="
ln -sf /usr/lib64/libudev.so.1 "$LIB/libudev.so"
ls -l "$LIB"

echo "=== configure ==="
cd "$W<USBIP_ROOT>"
make distclean >/dev/null 2>&1 || true
./configure --prefix="$PREFIX" --with-usbids-dir=/usr/share/hwdata \
            CPPFLAGS="-I$INC" LDFLAGS="-L$LIB" 2>&1 | grep -E "libudev|error| Error" | tail -6

echo "=== make ==="
make -j4 2>&1 | tail -10

echo "=== install ==="
make install 2>&1 | tail -6

echo "=== 结果 ==="
find "$PREFIX" -type f -perm -u+x 2>/dev/null | head
