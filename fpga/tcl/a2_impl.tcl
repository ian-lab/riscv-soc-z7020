#=============================================================================
# a2_impl.tcl - A2 板级完整实现（PS7 + a2_top DDR 数据通路）
#
# 目标：综合实现含 PS7 硬核 + a2_top 的完整设计，生成含 PS 配置的比特流，
#       供板卡验证（烧写 + FSBL + DDR 读写）。
#
# 综合方式：工程流程（launch_runs synth_1 / impl_1），让 Vivado 自动处理
#       BD/IP 依赖（axi_protocol_converter 内核、PS7 硬核等）。
#       top = design_1（BD 综合模块名）。
#
# 与 impl.tcl（fpga_top 纯 PL）的区别：
#   - top 是 design_1（BD 包裹，含 PS7 硬核）
#   - 约束用 BD 端口名（clk_0/key_0/led_0/rst_n_0/uart_*_0）
#   - PS7 DDR 配置由 ps7_init 在 FSBL 中完成（本流程只出比特流）
#
# 用法：vivado -mode batch -source a2_impl.tcl
#=============================================================================
set part xc7z020clg400-2
set root $HOME/projects/riscv-soc-z7020
set projdir $HOME/a2_bd_out/proj
set outdir /tmp/a2_impl
file mkdir $outdir

puts "=== A2 IMPL (PS7 + a2_top, project flow) ==="

#-----------------------------------------------------------------------------
# 1) 打开工程
#-----------------------------------------------------------------------------
open_project $projdir/a2_bd.xpr

#-----------------------------------------------------------------------------
# 2) 同步 BD（工程内 BD 若与仓库版本不一致则覆盖）
#-----------------------------------------------------------------------------
set eng_bd $projdir/a2_bd.srcs/sources_1/bd/design_1/design_1.bd
set bdrepo $root/fpga/bd/design_1.bd
if {[file exists $eng_bd]} {
    set eng_size [file size $eng_bd]
    set repo_size [file size $bdrepo]
    puts "BD sizes: eng=$eng_size repo=$repo_size"
    if {$eng_size != $repo_size} {
        puts "BD mismatch -> replacing with repo version"
        file delete -force $eng_bd
        file copy -force $bdrepo $eng_bd
    }
}
catch {reset_target all [get_files design_1.bd]}

# 2.5) 清理 IP cache（必须在 generate_target 之前）：
#   soc_0_0 IP 的 xci 引用 module_ref:a2_top，旧 cache 与工程源状态脱节时
#   generate_target/launch_runs 会复用旧产物或报 Failed to resolve reference。
#   删除 a2_bd.cache/ip 下全部条目，强制 generate_target 重新生成所有 IP。
set ip_cache_dir $projdir/a2_bd.cache/ip
if {[file exists $ip_cache_dir]} {
    foreach d [glob -nocomplain $ip_cache_dir/*] {
        file delete -force $d
    }
    puts "IP_CACHE_CLEARED_BEFORE_GEN"
} else {
    puts "IP_CACHE_DIR_ABSENT"
}

if {[catch {generate_target all [get_files design_1.bd]} e]} {
    puts "GENERATE_TARGET_FAIL: $e"
    exit 1
}
puts "GENERATE_TARGET_OK"

#-----------------------------------------------------------------------------
# 3) 约束：BD 端口名（clk_0/key_0/led_0/rst_n_0/uart_*_0）
#-----------------------------------------------------------------------------
set xdcfile $outdir/a2_wrapper.xdc
set fh [open $xdcfile w]
puts $fh {# A2 BD constraints (ports: clk_0/key_0/led_0/rst_n_0/uart_*_0)}
puts $fh {set_property -dict {PACKAGE_PIN K17  IOSTANDARD LVCMOS33} [get_ports clk_0]}
puts $fh {create_clock -period 20.000 -name clk_0 -waveform {0.000 10.000} [get_ports clk_0]}
puts $fh {set_property -dict {PACKAGE_PIN E17  IOSTANDARD LVCMOS33 PULLUP true} [get_ports rst_n_0]}
puts $fh {set_property -dict {PACKAGE_PIN M15  IOSTANDARD LVCMOS33} [get_ports {led_0[0]}]}
puts $fh {set_property -dict {PACKAGE_PIN G14  IOSTANDARD LVCMOS33} [get_ports {led_0[1]}]}
puts $fh {set_property -dict {PACKAGE_PIN M17  IOSTANDARD LVCMOS33} [get_ports {led_0[2]}]}
puts $fh {set_property -dict {PACKAGE_PIN G15  IOSTANDARD LVCMOS33} [get_ports {led_0[3]}]}
puts $fh {set_property -dict {PACKAGE_PIN M19  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key_0[0]}]}
puts $fh {set_property -dict {PACKAGE_PIN M20  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key_0[1]}]}
puts $fh {set_property -dict {PACKAGE_PIN L16  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key_0[2]}]}
puts $fh {set_property -dict {PACKAGE_PIN F16  IOSTANDARD LVCMOS33 PULLUP true} [get_ports {key_0[3]}]}
puts $fh {set_property -dict {PACKAGE_PIN R19  IOSTANDARD LVCMOS33} [get_ports uart_tx_0]}
puts $fh {set_property -dict {PACKAGE_PIN T19  IOSTANDARD LVCMOS33 PULLUP true} [get_ports uart_rx_0]}
puts $fh {set_false_path -from [get_ports {key_0[*]}]}
puts $fh {set_false_path -from [get_ports uart_rx_0]}
close $fh

# 加入约束（若已存在则跳过）
if {[lsearch -exact [get_files -quiet $xdcfile] $xdcfile] < 0} {
    add_files -norecurse $xdcfile
}
set_property used_in_implementation true [get_files $xdcfile]

#-----------------------------------------------------------------------------
# 4) 设置 top = design_1
#-----------------------------------------------------------------------------
set_property top design_1 [current_fileset]

#-----------------------------------------------------------------------------
# 4.5) BRAM 程序预载修复（reorder 版，三层根因）：
#   根因1：rv_bram_dp.v 的 $readmemh("prog.hex") 是相对路径，OOC run 工作
#          目录是 run 目录本身（runme.sh: cd $HD_PWD），那里没有 prog.hex
#          -> Synth 8-4445，BRAM INIT 为空，程序进不了比特流。
#   根因2：soc_0_0 IP 的 xci 引用 module_ref:a2_top，旧 IP cache 与工程源
#          状态脱节 -> 已在 2.5 段于 generate_target 之前清 cache 解决。
#   根因3：上一版修复顺序错误——先 copy prog.hex 再 reset_run，reset_run
#          清空 run 目录把刚复制的文件删掉，导致重综合时仍无 prog.hex。
#
#   reorder 修复：
#   a) prog.hex 加入工程 fileset（Vivado 自动拷贝到各 run 工作目录）。
#   b) 真正的"copy + launch"放在第 5 段：先 reset_run soc_0_0（清旧 DCP、
#      置 pending），再 copy prog.hex 进 OOC run 目录，最后才 launch_runs，
#      保证 copy 之后到综合启动之间不再有 reset。
#-----------------------------------------------------------------------------
set prog_hex_src $HOME/a2_bd_out/proj/prog.hex
set soc_ooc_dir  $projdir/a2_bd.runs/design_1_soc_0_0_synth_1
if {![file exists $prog_hex_src]} {
    puts "PROG_HEX_MISSING: $prog_hex_src"
    exit 1
}

# a) prog.hex 加入工程 fileset（Vivado 自动拷贝到各 run 工作目录）
if {[lsearch -exact [get_files -quiet prog.hex] prog.hex] < 0} {
    add_files -norecurse $prog_hex_src
    puts "PROG_HEX_ADDED_TO_FILESET"
} else {
    puts "PROG_HEX_ALREADY_IN_FILESET"
}
# 确保用于综合/实现/仿真
catch {set_property used_in_synthesis true [get_files prog.hex]}
catch {set_property used_in_implementation true [get_files prog.hex]}

#-----------------------------------------------------------------------------
# 5) 工程综合流程（reorder 关键段）：
#    顺序必须是：reset soc_0_0（清旧 DCP）-> copy prog.hex 进 OOC run 目录
#    -> reset synth_1/impl_1 -> launch_runs synth_1。
#    copy 必须紧贴 launch 之前，中间不得再有 reset_run（否则 run 目录
#    被清空，prog.hex 丢失，重蹈 Synth 8-4445 覆辙）。
#    注：BD 综合时 IP 用 stub（黑盒）属正常行为，impl_1 阶段 stitching OOC DCP
#-----------------------------------------------------------------------------
# 5a. 先 reset soc_0_0 OOC run（清掉旧 DCP，置 pending，触发重综合）
if {[llength [get_runs -quiet design_1_soc_0_0_synth_1]] > 0} {
    catch {reset_run design_1_soc_0_0_synth_1}
    puts "SOC_OOC_RESET_DONE"
} else {
    puts "SOC_OOC_RUN_NOT_FOUND (will be created by BD flow)"
}

# 5b. reset synth_1 / impl_1
catch {reset_run synth_1}
catch {reset_run impl_1}

# 5c. 紧贴 launch 之前：把最新 prog.hex 复制进 OOC run 工作目录
file mkdir $soc_ooc_dir
file copy -force $prog_hex_src $soc_ooc_dir/prog.hex
puts "PROG_HEX_COPIED_TO_OOC: [file size $soc_ooc_dir/prog.hex] bytes"

# 5d. 启动综合
if {[catch {launch_runs synth_1} e]} {
    puts "SYNTH_LAUNCH_FAIL: $e"
    exit 1
}
puts "SYNTH_LAUNCHED"
if {[catch {wait_on_run synth_1} e]} {
    puts "SYNTH_WAIT_FAIL: $e"
    exit 1
}
puts "SYNTH_OK"

# 检查综合状态（匹配 "Complete" 而非完整字符串）
set synth_status [get_property STATUS [get_runs synth_1]]
puts "SYNTH_STATUS: $synth_status"
if {[string first "Complete" $synth_status] < 0} {
    puts "SYNTH_FAIL: status=$synth_status"
    exit 1
}

#-----------------------------------------------------------------------------
# 6) 工程实现流程：launch_runs impl_1，等待完成
#-----------------------------------------------------------------------------
if {[catch {launch_runs impl_1 -to_step write_bitstream} e]} {
    puts "IMPL_LAUNCH_FAIL: $e"
    exit 1
}
puts "IMPL_LAUNCHED"
if {[catch {wait_on_run impl_1} e]} {
    puts "IMPL_WAIT_FAIL: $e"
    exit 1
}
puts "IMPL_OK"

set impl_status [get_property STATUS [get_runs impl_1]]
puts "IMPL_STATUS: $impl_status"

#-----------------------------------------------------------------------------
# 7) 收集产物到 outdir
#-----------------------------------------------------------------------------
set impl_dir [get_property DIRECTORY [get_runs impl_1]]
puts "IMPL_DIR: $impl_dir"

foreach f {design_1_wrapper.bit design_1.bit} {
    set src $impl_dir/$f
    if {[file exists $src]} {
        file copy -force $src $outdir/a2_soc.bit
        puts "BITSTREAM_COPIED: $f"
        break
    }
}

# 时序报告
set timing_rpt [glob -nocomplain $impl_dir/*timing_summary*.rpt]
if {[llength $timing_rpt] > 0} {
    file copy -force [lindex $timing_rpt 0] $outdir/timing.rpt
}

# WNS
set wns "N/A"
if {[file exists $outdir/timing.rpt]} {
    set fh [open $outdir/timing.rpt r]
    set content [read $fh]
    close $fh
    if {[regexp {WNS\(ns\)\s*\|\s*([-0-9.]+)} $content -> w]} {
        set wns $w
    }
}
puts "WNS: $wns"

puts "BITSTREAM_WRITTEN"
puts "IMPL_DONE"
exit 0