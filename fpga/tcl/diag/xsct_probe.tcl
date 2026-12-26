# xsct 探测：连 hw_server，看能看到什么 JTAG 目标
puts "=== connect ==="
if {[catch {connect} err]} {
    puts "CONNECT_FAIL: $err"
    exit 1
}
puts "CONNECT_OK"
puts "TARGETS: [targets]"
if {[catch {puts "JTAGS: [jtag targets]"} e]} { puts "jtag targets: $e" }
if {[catch {puts "JTAGMON: [jtagmon -h]"} e]} { }
puts "=== end ==="
exit 0
