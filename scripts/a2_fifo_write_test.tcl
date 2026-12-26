#=============================================================================
# a2_fifo_write_test.tcl - 写已知字符到 DBG_TX 再读回验证（任务 #41 诊断）
# 用法: xsdb a2_fifo_write_test.tcl <port>
#=============================================================================
set port [lindex $argv 0]
if {$port eq ""} { set port 3212 }

connect -host 127.0.0.1 -port $port

set tlist {}
for {set i 0} {$i < 20} {incr i} {
    catch {set tlist [targets]}
    if {[llength $tlist] > 0} { break }
    after 300
}

# 选 APU target 做 mwr/mrd（PS 侧访问 PL 窗口 0x4000_0000+）
if {[catch {targets -nocase -set -filter {name =~ "*APU*"}} e]} {
    puts "SELECT_APU_FAIL: $e"; exit 1
}

# 使能 level shifter（SLCR_LEVEL_SHIFTER = 0xF8000004, bit0=A9 MPU, bit1=DMA）
mwr -force 0xF8000008 0x0000DF0D
mwr -force 0xF8000004 0x00000003
mwr -force 0xF8000008 0x00000000
puts "LEVEL_SHIFTERS_ENABLED"

# 记录当前 wptr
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

# 切回 JTAG target 读 FIFO
if {[catch {jtag targets -set -nocase -filter {name =~ "*xc7z020*"}} e]} {
    puts "SELECT_JTAG_FAIL: $e"; exit 1
}

set st0 [read_at 0]
set wp0 [expr {($st0 >> 20) & 0x7FF}]
puts "WPTR_BEFORE: $wp0"

# 切回 APU 写 DBG_TX = 'Z' (0x5A) x3
if {[catch {targets -nocase -set -filter {name =~ "*APU*"}} e]} {
    puts "SELECT_APU_FAIL2: $e"; exit 1
}
mwr 0x40000010 0x5A
mwr 0x40000010 0x5A
mwr 0x40000010 0x5A
after 200

# 切回 JTAG 读
if {[catch {jtag targets -set -nocase -filter {name =~ "*xc7z020*"}} e]} {
    puts "SELECT_JTAG_FAIL2: $e"; exit 1
}
set st1 [read_at 0]
set wp1 [expr {($st1 >> 20) & 0x7FF}]
puts "WPTR_AFTER: $wp1"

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

# 读 wp0..wp0+5 位置的数据
for {set i $wp0} {$i < $wp0 + 6} {incr i} {
    set d [read_byte $i]
    puts [format "POS %03d: %02X '%c'" $i $d $d]
}
exit 0