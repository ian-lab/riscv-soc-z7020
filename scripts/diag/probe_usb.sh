#!/bin/bash
# 探测 WSL 侧构建 USB 直通所需的软件条件
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
echo -n "sudo 免密: "
if sudo -n true 2>/dev/null; then echo YES; else echo NO; fi
echo -n "dnf: "; command -v dnf || echo "无"
echo "=== 仓库里能否装到 usbip / usbutils ==="
dnf -q list --available usbip usbutils 2>/dev/null | tail -8 || echo "查询失败"
echo "=== openFPGALoader ==="
command -v openFPGALoader || echo "未安装"
echo "=== Vivado hw_server ==="
ls -l $HOME/Xilinx/Vivado/2018.3/bin/hw_server 2>/dev/null || echo "无"
echo "=== 已装的 libusb ==="
rpm -qa 2>/dev/null | grep -iE "^libusb|libftdi" || echo "无"
