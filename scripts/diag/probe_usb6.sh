#!/bin/bash
# 探测 usbip 客户端源码的可获取来源
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
probe() {
    local url="$1"
    local code
    code=$(timeout 40 curl -sL -o /dev/null -w '%{http_code}' --ssl-no-revoke "$url" 2>/dev/null)
    printf "%-90s %s\n" "$url" "$code"
}
probe "https://github.com/usbip/usbip"
probe "https://codeload.github.com/usbip/usbip/tar.gz/refs/heads/master"
probe "https://github.com/usbip/usbip/archive/refs/heads/master.tar.gz"
probe "https://cdn.kernel.org/pub/linux/kernel/v6.x/linux-6.6.87.tar.xz"
echo "=== git ==="
command -v git && git --version
echo "=== 本地是否已有内核源码 ==="
ls -d /usr/src/kernels/* 2>/dev/null || echo "无 kernel-devel"
