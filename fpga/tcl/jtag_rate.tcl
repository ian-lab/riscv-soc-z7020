# 测 JTAG 扫描速率：执行 N 次 USER1 drshift 并计时
connect
jtag targets -set -nocase -filter {name =~ "*xc7z020*"}

set s [jtag sequence]
$s state IDLE
$s irshift -state IDLE -integer 6 0x02
$s drshift -capture -state IDLE -integer 32 0

# 预热
$s run -integer

set N 100
set t0 [clock milliseconds]
for {set i 0} {$i < $N} {incr i} {
    $s run -integer
}
set dt [expr {[clock milliseconds] - $t0}]
puts "SCANS: $N"
puts "ELAPSED_MS: $dt"
if {$dt > 0} {
    puts "SCAN_PER_SEC: [expr {$N * 1000 / $dt}]"
    puts "US_PER_SCAN: [expr {$dt * 1000 / $N}]"
}
exit 0
