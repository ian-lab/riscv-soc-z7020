#=============================================================================
# b2_v12_forensics.tcl - OCM global readback for fsbl_ready_v12.elf (nm-verified
# addresses) + GP0 mailbox live context (-force) + core ACK / heartbeat checks.
# Read-only; ends with con.
# Expected (healthy run): result=0 errs=0 phase=3 soc_start=1 step=6 chunk=C
#   seq_sent=1 bc=1 rb_id=4D423100 rb0=1 rb1=C0DE0100 rb2=00010001
#   GP0 live: seq_w=1 cmd=C0DE0100 pay=10001 status=0 seq_r=1 pl_pay=41434B31
#             mb_id=4D423100 hb advancing (LIVE)
# Carrier: acceptance bit runs sw/apps/mb_handshake.c which ACKs the v1
#   broadcast, so CORE_ACKED is part of the PASS verdict.
# Addresses from verify/staging/b2_ready_build_v12/nm_out.txt:
#   D: g_result 0x6c8 | g_errs 0x6cc | rb_id 0x6d0 | rb0 0x6d4 | rb1 0x6d8 | rb2 0x6dc
#   B: g_phase 0x2230 | g_soc_start 0x2234 | step 0x2238 | chunk 0x223c
#      seq_sent 0x2240 | bc 0x2244
# Note: bare mrd works for OCM (no memory-map gate); GP0 aperture needs -force.
# Usage: xsdb.bat verify\b2_v12_forensics.tcl [port]
#=============================================================================
set port [lindex $argv 0]
if {$port eq ""} { set port 3121 }

puts "=== B2 V12 FORENSICS ==="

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

proc stop_retry {} {
    for {set i 0} {$i < 3} {incr i} {
        if {![catch {stop}]} { return 1 }
        after 200
    }
    return 0
}

proc hexparsed {s} {
    set s [string trim $s]
    set w [split $s]
    set tok [lindex $w end]
    set tl [string tolower $tok]
    if {[regexp {^0x([0-9a-f]+)$} $tl -> h]} { return [expr 0x$h] }
    if {[regexp {^([0-9a-f]+)$} $tl -> h]} { return [expr 0x$h] }
    return -1
}

if {![connect_retry $port]} { puts "CONNECT_FAIL"; exit 1 }
if {![sel {name =~ "*APU*"}]} { puts "NO_APU"; exit 1 }
if {![stop_retry]} { puts "STOP_FAIL"; catch {con}; exit 1 }
after 300

foreach {nm ad} {
    g_result 0x6c8 g_errs 0x6cc
    g_mb_rb_id 0x6d0 g_mb_rb0 0x6d4 g_mb_rb1 0x6d8 g_mb_rb2 0x6dc
    g_phase 0x2230 g_soc_start 0x2234
    g_mb_step 0x2238 g_mb_chunk 0x223c g_mb_seq_sent 0x2240 g_mb_bc 0x2244
} {
    set v "READ_ERR"
    catch { set v [mrd $ad 1] }
    puts "$nm = $v"
    set P($nm) [hexparsed $v]
}

# Progress markers emitted BEFORE the verdict loop so orchestration always sees
# them even if a later section errors out.
puts "DBG_PARSED result=$P(g_result) errs=$P(g_errs) phase=$P(g_phase) soc_start=$P(g_soc_start) step=$P(g_mb_step) chunk=$P(g_mb_chunk) seq_sent=$P(g_mb_seq_sent) bc=$P(g_mb_bc) rb_id=$P(g_mb_rb_id) rb0=$P(g_mb_rb0) rb1=$P(g_mb_rb1) rb2=$P(g_mb_rb2)"
if {$P(g_mb_bc) == 1} { puts "BC_DONE=1" } else { puts "BC_DONE=0" }

set ok 1
set mism ""
foreach {k want} {
    g_result 0x0 g_errs 0x0 g_phase 0x3 g_soc_start 0x1
    g_mb_step 0x6 g_mb_chunk 0xC g_mb_seq_sent 0x1 g_mb_bc 0x1
    g_mb_rb_id 0x4D423100 g_mb_rb0 0x1 g_mb_rb1 0xC0DE0100 g_mb_rb2 0x10001
} {
    set got $P($k)
    if {$got != $want} {
        set ok 0
        append mism " $k=$got want=$want"
    }
}

puts "--- GP0 mailbox live context (-force) ---"
foreach {nm ad} {
    seq_w 0x40000000 cmd 0x40000004 pay 0x40000008 status 0x4000000C
    seq_r 0x40000010 pl_pay 0x40000014 mb_id 0x40000018 hb0 0x4000001C
} {
    set v "READ_ERR"
    catch { set v [mrd -force $ad 1] }
    puts "$nm = $v"
    set G($nm) [hexparsed $v]
}
set hb1 "READ_ERR"
catch { set hb1 [mrd -force 0x4000001C 1] }
puts "hb1 = $hb1"
set G(hb1) [hexparsed $hb1]

# Core ACK check: carrier firmware echoes seq into {10} and writes ACK1 into {14}.
set ack_ok 1
if {$G(seq_r) != 1 || $G(pl_pay) != 0x41434B31} { set ack_ok 0 }
if {$ack_ok} {
    puts "ACK_VERDICT: CORE_ACKED seq_r=$G(seq_r) pay=$G(pl_pay)"
} else {
    puts "ACK_VERDICT: ACK_MISSING_OR_BAD seq_r=$G(seq_r) pay=$G(pl_pay)"
}
if {$G(hb0) >= 0 && $G(hb1) >= 0 && $G(hb0) != $G(hb1)} {
    puts "HB_VERDICT: LIVE"
} else {
    puts "HB_VERDICT: FROZEN_OR_UNREAD hb0=$G(hb0) hb1=$G(hb1)"
}

if {$ok && $ack_ok} {
    puts "VERDICT: B2_V12_FORENSICS_PASS"
} else {
    puts "VERDICT: B2_V12_FORENSICS_FAIL ocm_ok=$ok ack_ok=$ack_ok mismatches:$mism"
}

catch {con}
puts "V12_FORENSICS_DONE"
exit 0