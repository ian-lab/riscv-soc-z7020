# xsct 烧写：把比特流下载到 PL
#   xsct xsct_program.tcl <bitfile>
set bit [lindex $argv 0]
if {$bit eq ""} { set bit "$HOME/projects/riscv-soc-z7020/out/riscv_soc.bit" }
if {![file exists $bit]} { puts "PROGRAM_RESULT: FAIL 找不到 $bit"; exit 1 }
puts "BITFILE: $bit  ([file size $bit] 字节)"

connect

# 先枚举一次，才会真正打开 JTAG 链（否则电缆显示 closed）
puts "TARGETS: [targets]"
puts "JTAGS: [jtag targets]"

set ok 0
foreach filt {{name =~ "*APU*"} {name =~ "*xc7z020*"}} {
    if {[catch {targets -set -nocase -filter $filt} e]} {
        puts "选择目标失败 ($filt): $e"; continue
    }
    puts "已选中目标: [targets]"
    if {![catch {fpga -f $bit} err]} { set ok 1; break }
    puts "  fpga -f 失败: $err"
    if {![catch {fpga -f $bit -no-rev-check} err2]} { set ok 1; break }
    puts "  fpga -f -no-rev-check 失败: $err2"
}

if {$ok} {
    puts "PROGRAM_RESULT: OK"
} else {
    puts "PROGRAM_RESULT: FAIL"
    exit 1
}
exit 0
