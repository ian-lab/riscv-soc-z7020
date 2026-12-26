#=============================================================================
# microzus_20.xdc - MicroZus-20 (XC7Z020-2CLG400I) 引脚与时钟约束
#
# 依据：MicroZUS 用户手册 Rev1.0 表 2-3 / 2-4 / 2-5 / 2-6 / 2-9
#       Demo\pl_led_stream_7020 与 pl_key_detect_7020 的官方 XDC
#
# 时钟  PL_CLK_50M  K17  50 MHz 3.3V 有源晶振
# 复位  FPGA_GRST   E17  K7 按键，低有效
# LED   D8~D11      M15 / G14 / M17 / G15
#       注意：实测为「低电平点亮」（原理图四路 PNP，基极拉低才导通）。
#       电气反相在 rtl/soc/fpga_top.v 里统一处理，SoC 内部仍是 1=点亮。
# KEY   K1~K4       M19 / M20 / L16 / F16，上拉，按下为低
#
# UART 说明：板载 USB-UART 的 CP2102 接在 PS 的 MIO48/MIO49（PS UART1），
# 纯 PL 设计无法驱动。故 UART 引到 JM1 排针，需外接 3.3V USB-TTL：
#   JM1 Pin9  FPGA_GPIO_0_34  R19  -> uart_tx
#   JM1 Pin10 FPGA_GPIO_25_34 T19  <- uart_rx
#   JM1 Pin12 GND
#=============================================================================

#--------------------------------------------------------------------------
# 时钟
#--------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN K17  IOSTANDARD LVCMOS33} [get_ports clk]
create_clock -period 20.000 -name clk -waveform {0.000 10.000} [get_ports clk]

#--------------------------------------------------------------------------
# 复位（按键 K7，按下拉低）
#--------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN E17  IOSTANDARD LVCMOS33} [get_ports rst_n]

#--------------------------------------------------------------------------
# 用户 LED（高有效）
#--------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN M15  IOSTANDARD LVCMOS33} [get_ports {led[0]}]
set_property -dict {PACKAGE_PIN G14  IOSTANDARD LVCMOS33} [get_ports {led[1]}]
set_property -dict {PACKAGE_PIN M17  IOSTANDARD LVCMOS33} [get_ports {led[2]}]
set_property -dict {PACKAGE_PIN G15  IOSTANDARD LVCMOS33} [get_ports {led[3]}]

#--------------------------------------------------------------------------
# 用户按键（上拉，按下为低）
#--------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN M19  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key[0]}]
set_property -dict {PACKAGE_PIN M20  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key[1]}]
set_property -dict {PACKAGE_PIN L16  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key[2]}]
set_property -dict {PACKAGE_PIN F16  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key[3]}]

#--------------------------------------------------------------------------
# UART（经 JM1 排针，外接 USB-TTL）
#--------------------------------------------------------------------------
set_property -dict {PACKAGE_PIN R19  IOSTANDARD LVCMOS33} [get_ports uart_tx]
set_property -dict {PACKAGE_PIN T19  IOSTANDARD LVCMOS33 PULLUP true} [get_ports uart_rx]

#--------------------------------------------------------------------------
# 异步输入：按键与 uart_rx 与系统时钟无关，无需时序分析
#--------------------------------------------------------------------------
set_false_path -from [get_ports {key[*]}]
set_false_path -from [get_ports uart_rx]
