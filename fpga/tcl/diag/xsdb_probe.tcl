# 探测 xsdb 是否支持底层 JTAG 扫描（BSCANE2 需要 irscan/drscan 能力）
set rc [catch {help jtag} out]
puts "=== help jtag rc=$rc ==="
puts $out
puts "=== 相关命令 ==="
foreach c {jtag drscan irscan jtag_seq} {
    puts "$c: [info commands $c]"
}
puts "=== 全部含 jtag 的命令 ==="
puts [lsort [info commands *jtag*]]
exit 0
