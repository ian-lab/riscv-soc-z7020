# RTL 综合冒烟：确认 P2 的 RTL 可被 Vivado 接受并推断出 BRAM
set part xc7z020clg400-2
set root $HOME/projects/riscv-soc-z7020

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
    $root/rtl/dbg/rv_jtag_dbg.v \
]

read_verilog -sv $root/rtl/core/riscv_defs.vh

synth_design -top riscv_soc -part $part -mode out_of_context
report_utilization -file /tmp/synth_util.rpt
report_timing_summary -file /tmp/synth_timing.rpt -max_paths 5

# ---- 校验 BRAM 是否真的带上了程序 ----
set cells [get_cells -hier -filter {REF_NAME =~ RAMB36E1}]
puts "RAMB36_COUNT: [llength $cells]"
set fo [open /tmp/bram_init.txt w]
foreach c $cells {
    set nm [get_property NAME $c]
    set i0 [get_property INIT_00 $c]
    puts $fo "$nm [string range $i0 0 80]"
}
close $fo
puts "BRAM_INIT_WRITTEN"

if {[file exists prog.hex]} {
    set fh [open prog.hex r]
    set words {}
    for {set i 0} {$i < 8} {incr i} {
        lappend words [string trim [gets $fh]]
    }
    close $fh
    puts "PROG_FIRST8: [join $words .]"
} else {
    puts "PROG_HEX_MISSING"
}

puts "SYNTH_DONE"
