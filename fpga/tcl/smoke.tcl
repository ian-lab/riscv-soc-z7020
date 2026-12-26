# Vivado 批处理冒烟测试：确认器件可用 + 流程可跑
puts "=== VIVADO SMOKE TEST ==="
puts "version: [version -short]"

set parts [get_parts xc7z020clg400*]
puts "PART_COUNT: [llength $parts]"
foreach p $parts { puts "  PART: $p" }

set dev [get_parts xc7z020clg400-2]
if {[llength $dev] == 0} {
    puts "RESULT: PART_NOT_SUPPORTED"
    exit 2
}
puts "RESULT: PART_OK [lindex $dev 0]"
exit 0
