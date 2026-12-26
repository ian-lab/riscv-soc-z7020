#=============================================================================
# impl.tcl - 完整实现流程（综合 -> 布局布线 -> 时序 -> 比特流）
#
# 前置条件：工作目录下存在 prog.hex（BRAM 预载文件）
#=============================================================================
set part xc7z020clg400-2
set root $HOME/projects/riscv-soc-z7020
set outdir /tmp/riscv_impl
file mkdir $outdir

read_verilog [list \
    $root/rtl/core/rv_regfile.v \
    $root/rtl/core/rv_decoder.v \
    $root/rtl/core/rv_alu.v \
    $root/rtl/core/rv_muldiv.v \
    $root/rtl/core/rv_csr.v \
    $root/rtl/core/riscv_core.v \
    $root/rtl/bus/rv_axi_lite_master.v \
    $root/rtl/bus/rv_axi_lite_demux.v \
    $root/rtl/bus/rv_axi_lite_bram_slv.v \
    $root/rtl/bus/rv_axi_lite_misc_slv.v \
    $root/rtl/bus/rv_axi_lite_csr_slv.v \
    $root/rtl/bus/rv_ddr_slv.v \
    $root/rtl/periph/rv_uart.v \
    $root/rtl/periph/rv_gpio.v \
    $root/rtl/periph/rv_clint.v \
    $root/rtl/soc/rv_bram_dp.v \
    $root/rtl/soc/riscv_soc.v \
    $root/rtl/soc/fpga_top.v \
    $root/rtl/soc/a2_top.v \
    $root/rtl/dbg/rv_jtag_dbg.v \
]

read_xdc $root/fpga/constrs/microzus_20.xdc

set_property include_dirs [list $root/rtl/core] [current_fileset]

synth_design -top fpga_top -part $part

# 频率扫描入口：设置环境变量 CLK_PERIOD（ns）可覆盖时钟约束，
# 用来测这个设计的实际最高频率。不设置则沿用 XDC 里的 20 ns（50 MHz）。
# 注意 create_clock 必须在本设计已打开之后调用（read_xdc 之后、synth 之前不行）。
if {[info exists ::env(CLK_PERIOD)] && $::env(CLK_PERIOD) ne ""} {
    set p $::env(CLK_PERIOD)
    puts "CLK_PERIOD_OVERRIDE: $p ns ([format %.2f [expr {1000.0/$p}]] MHz)"
    create_clock -period $p -name clk -waveform [list 0 [expr {$p/2.0}]] [get_ports clk]
}

write_checkpoint -force $outdir/post_synth.dcp
report_utilization -file $outdir/util_synth.rpt

opt_design
place_design
route_design

write_checkpoint -force $outdir/post_route.dcp
report_utilization   -file $outdir/util_impl.rpt
report_timing_summary -file $outdir/timing.rpt -max_paths 10

set wns [get_property SLACK [lindex [get_timing_paths -max_paths 1 -nworst 1 -setup] 0]]
puts "WNS: $wns"

# 最差路径的起止点，用于判断瓶颈在哪一类逻辑上
set tp [lindex [get_timing_paths -max_paths 1 -nworst 1 -setup] 0]
if {[llength $tp] > 0} {
    puts "CRIT_FROM: [get_property STARTPOINT_PIN $tp]"
    puts "CRIT_TO:   [get_property ENDPOINT_PIN  $tp]"
    puts "CRIT_DELAY:[get_property DATAPATH_DELAY $tp]"
}

write_bitstream -force $outdir/riscv_soc.bit
puts "BITSTREAM_WRITTEN"
puts "IMPL_DONE"
