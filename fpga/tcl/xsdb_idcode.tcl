# 验证 host 侧原始 JTAG 扫描：读回 xc7z020 的 IDCODE
connect
puts "JTAG: [jtag targets]"

# 选中 xc7z020 所在的 JTAG 链路
if {[catch {jtag targets -set -nocase -filter {name =~ "*xc7z020*"}} e]} {
    puts "select fail: $e"
}
puts "AFTER: [jtag targets]"

set s [jtag sequence]
$s state RESET
# RESET 之后器件自动装入 IDCODE 指令，直接扫 32 位即可
$s drshift -capture -state IDLE -integer 32 0
set v [$s run -integer]
puts "IDCODE_RAW = $v"
if {[string is integer -strict $v]} {
    puts [format "IDCODE = 0x%08X" $v]
} else {
    puts [format "IDCODE = %s" $v]
}
exit 0
