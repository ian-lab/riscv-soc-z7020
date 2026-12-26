#=============================================================================
# a2_slcr_probe.tcl - 回读 SLCR level shifter 寄存器确认写入生效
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

if {[catch {targets -nocase -set -filter {name =~ "*APU*"}} e]} {
    puts "SELECT_APU_FAIL: $e"; exit 1
}

puts "===BEFORE==="
puts "SLCR_LOCK(0xF8000008): [mrd 0xF8000008 1]"
puts "LS_CTRL(0xF8000004):   [mrd 0xF8000004 1]"

# 解锁 -> 写 LS -> 锁回
mwr -force 0xF8000008 0x0000DF0D
mwr -force 0xF8000004 0x00000003
mwr -force 0xF8000008 0x00000000

puts "===AFTER==="
puts "SLCR_LOCK(0xF8000008): [mrd 0xF8000008 1]"
puts "LS_CTRL(0xF8000004):   [mrd 0xF8000004 1]"

# 再试 mwr PL 窗口
if {[catch {mwr 0x40000010 0x5A} e]} {
    puts "MWR_PL_FAIL: $e"
} else {
    puts "MWR_PL_OK"
}
exit 0