#=============================================================================
# a2_gen_ps7_init.tcl - 为 A2 BD 工程生成 ps7_init（DDR 初始化代码）
# 警告（2026-12-13）：仓库 fpga/bd/design_1.bd 陈旧快照已移除（见 fpga/bd/README.md）。
#   bdrepo 变量当前指向不存在的文件；复用本脚本前必须重指真实谱系 BD
#   （workspace _archive/legacy_dirs/bd_import_ext/design_1.bd）。
#
# 流程：
#   1) 打开 a2_bd 工程（含 A2-3 BD：a2_top + HP0 + axi_conv）
#   2) 同步 BD（若工程内 BD 与仓库版本不一致则用仓库版本覆盖）
#   3) generate_target all（生成 ps7 IP 输出产品，含 ps7_init）
#   4) 定位 ps7_init.c/h/tcl 并复制到仓库 fpga/ps7_init/
#
# 用法：vivado -mode batch -source a2_gen_ps7_init.tcl
#=============================================================================
set part xc7z020clg400-2
set root $HOME/projects/riscv-soc-z7020
set projdir $HOME/a2_bd_out/proj
set bdrepo $root/fpga/bd/design_1.bd
set outdir $root/fpga/ps7_init

puts "=== A2 GEN PS7_INIT ==="
file mkdir $outdir

#-----------------------------------------------------------------------------
# 1) 打开工程
#-----------------------------------------------------------------------------
open_project $projdir/a2_bd.xpr

#-----------------------------------------------------------------------------
# 2) 同步 BD：工程内 BD 若与仓库版本不一致，用仓库版本覆盖
#-----------------------------------------------------------------------------
set eng_bd $projdir/a2_bd.srcs/sources_1/bd/design_1/design_1.bd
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

#-----------------------------------------------------------------------------
# 3) 重新导入 BD
#-----------------------------------------------------------------------------
catch {reset_target all [get_files design_1.bd]}
if {[catch {sync_design_files} e]} { puts "sync_design_files: $e" }

#-----------------------------------------------------------------------------
# 4) generate_target all
#-----------------------------------------------------------------------------
if {[catch {generate_target all [get_files design_1.bd]} e]} {
    puts "GENERATE_TARGET_FAIL: $e"
    exit 1
}
puts "GENERATE_TARGET_OK"

#-----------------------------------------------------------------------------
# 5) 定位 ps7_init 文件并复制（用 shell find，Tcl 内递归不可靠）
#-----------------------------------------------------------------------------
set found 0
foreach base {ps7_init.c ps7_init.h ps7_init.tcl ps7_init_gpl.c ps7_init_gpl.h} {
    set hits [exec find $projdir -name $base -type f 2>/dev/null]
    foreach f $hits {
        puts "FOUND: $f"
        file copy -force $f $outdir/[file tail $f]
        set found 1
    }
}

if {$found} {
    puts "PS7_INIT_EXPORT_OK"
} else {
    puts "PS7_INIT_EXPORT_FAIL"
    exit 1
}
exit 0