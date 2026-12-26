#=============================================================================
# b2_resume_a9.tcl - Resume A9 after a3_cold_boot.tcl exits HALTED.
# Why: its magic poll loop breaks BEFORE con when 600DCAFE is seen, so the
# FSBL READY-broadcast tail (settle ~8.1 s nominal @667 MHz) never runs until
# an explicit resume. Read-only otherwise; ends running.
# Usage: xsdb.bat verify\b2_resume_a9.tcl [port]
#=============================================================================
set port [lindex $argv 0]
if {$port eq ""} { set port 3121 }

puts "=== B2 RESUME A9 ==="

proc connect_retry {port} {
    for {set i 0} {$i < 10} {incr i} {
        if {![catch {connect -host 127.0.0.1 -port $port} e]} { return 1 }
        after 500
    }
    return 0
}

proc sel {filt {retry 8}} {
    for {set i 0} {$i < $retry} {incr i} {
        if {![catch {targets -set -nocase -filter $filt}]} { return 1 }
        after 500
    }
    return 0
}

if {![connect_retry $port]} { puts "CONNECT_FAIL"; exit 1 }
if {![sel {name =~ "*APU*"}]} { puts "NO_APU"; exit 1 }
catch {con}
after 300
puts "A9_RESUMED"
exit 0