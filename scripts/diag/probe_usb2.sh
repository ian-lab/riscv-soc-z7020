#!/bin/bash
# 检查 Xilinx 的 USB 电缆驱动依赖（udev 规则 / libusb），判断直通后能否被 hw_server 直接驱动
unset PYTHONHOME PYTHONPATH LD_LIBRARY_PATH
echo "=== Xilinx udev 规则 ==="
ls -1 /etc/udev/rules.d/ 2>/dev/null | grep -i -E "xilinx|digilent|ftdi" || echo "无 Xilinx udev 规则"
echo "=== 规则内容（若有） ==="
cat /etc/udev/rules.d/*xilinx*ftdi* 2>/dev/null | head -20
echo "=== Vivado 自带 libusb ==="
find $HOME/Xilinx/Vivado/2018.3/lib -maxdepth 1 -name "libusb*" 2>/dev/null
echo "=== hw_server 依赖 ==="
ldd $HOME/Xilinx/Vivado/2018.3/lib/lnx64.o/hw_server 2>/dev/null | grep -iE "usb|not found" || echo "（未找到二进制或无需 usb 库）"
echo "=== 当前内核 vhci ==="
lsmod 2>/dev/null | grep -i vhci || echo "vhci-hcd 未加载"
