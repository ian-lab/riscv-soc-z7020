# 细查 jtag sequence 的 API：能否做任意 IR/DR 扫描
foreach c {jtag\ sequence jtag sequence} {}
set rc [catch {help {jtag sequence}} out]
puts "=== help jtag sequence (rc=$rc) ==="
puts $out
puts "=== 尝试创建序列对象 ==="
if {![catch {set s [jtag sequence]} e]} {
    puts "对象创建成功: $s"
    puts "可用子命令: [lsort [info commands $s*]]"
    puts "--- 尝试 irscan ---"
    if {[catch {$s irscan -help} e2]} { puts "irscan help: $e2" } else { puts $e2 }
} else {
    puts "创建失败: $e"
}
exit 0
