#=============================================================================
# a2_fifo_probe.tcl - 直接读 JTAG DBG FIFO 前 N 字节原始值（任务 #41 诊断）
# 用法: xsdb a2_fifo_probe.tcl <port> [nbytes]
#=============================================================================
set port [lindex $argv 0]
if {$port eq ""} { set port 3212 }
set nbytes [lindex $argv 1]
if {$nbytes eq ""} { set nbytes 64 }

connect -host 127.0.0.1 -port $port

set tlist {}
for {set i 0} {$i < 20} {incr i} {
    catch {set tlist [targets]}
    if {[llength $tlist] > 0} { break }
    after 300
}

if {[catch {jtag targets -set -nocase -filter {name =~ "*xc7z020*"}} e]} {
    puts "SELECT_JTAG_FAIL: $e"; exit 1
}

set g_scans 0
proc read_at {addr} {
    global g_scans
    set s [jtag sequence]
    $s state IDLE
    $s irshift -state IDLE -integer 6 0x02
    $s drshift -capture -state IDLE -integer 32 [expr {$addr & 0x3FF}]
    set v [$s run -integer]
    incr g_scans
    if {$v < 0} { set v [expr {$v + 0x100000000}] }
    return $v
}

# 先读状态字（addr=0 返回 wptr）
set st [read_at 0]
puts "STATUS_RAW: [format %08X $st]"
puts "WPTR: [expr {($st >> 20) & 0x7FF}]"
puts "VALID_BIT: [expr {($st >> 31) & 1}]"

# 逐字节读前 nbytes（用 addr+1 流水对齐，每字节两读一致采信）
proc read_data {addr} {
    return [expr {([read_at [expr {$addr + 1}]] >> 12) & 0xFF}]
}
proc read_byte {addr} {
    set a [read_data $addr]
    set b [read_data $addr]
    if {$a == $b} { return $a }
    set c [read_data $addr]
    if {$c == $a} { return $c }
    return $b
}

puts "===BYTES==="
for {set i 0} {$i < $nbytes} {incr i} {
    set d [read_byte $i]
    puts [format "%03d: %02X '%c'" $i $d $d]
}
puts "SCANS: $g_scans"
exit 0