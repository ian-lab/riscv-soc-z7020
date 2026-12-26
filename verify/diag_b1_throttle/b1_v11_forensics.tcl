#=============================================================================
# b1_v11_forensics.tcl - v11 forensics dump (read-only, ends con).
# Addresses (nm-verified):
#   D: result 0x934 | errs 0x938 | pmnc_r0 0x93c | pmnc_r1 0x940
#      pmcntr_raw 0x944 | self_delta 0x948 | hb_t0 0x94c
#      slcr_108/168/170 0x950/54/58 | sctlr 0x95c
#      rb_id/rb0/rb1/rb2 0x960/64/68/6c | slcr_late 0x970/74/78
#   B: phase 0x24d0 | soc_start 0x24d4 | pmcc_alive 0x24d8 | step 0x24dc
#      micro 0x24e0 | chunk 0x24e4 | seq_sent 0x24e8 | bc 0x24ec
#      chunk_pm[12] 0x24f0 | pm_micro[96] 0x2520 | chunk_hb[12] 0x26a0
#      key_hist[384] 0x26d0 | chunk_key[48] 0x2cd0 | chunk_dt[12] 0x2d90
#      slcr_win[17] 0x2dc0
# Usage: xsdb.bat verify\b1_v11_forensics.tcl [port]
#=============================================================================
set port [lindex $argv 0]
if {$port eq ""} { set port 3121 }

puts "=== B1 V11 FORENSICS ==="

proc connect_retry {port} {
    for {set i 0} {$i < 10} {incr i} {
        if {![catch {connect -host 127.0.0.1 -port $port} e]} { return 1 }
        after 500
    }
    return 0
}
connect_retry $port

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

if {![sel {name =~ "*APU*"}]} { puts "NO_APU"; exit 1 }
if {![stop_retry]} { puts "STOP_FAIL"; catch {con}; exit 1 }
after 300

foreach {nm ad} {
    g_result 0x934 g_errs 0x938
    g_pmnc_r0 0x93c g_pmnc_r1 0x940 g_pmcntr_raw 0x944 g_pm_self_delta 0x948
    g_hb_t0 0x94c
    g_slcr_108 0x950 g_slcr_168 0x954 g_slcr_170 0x958 g_sctlr 0x95c
    g_mb_rb_id 0x960 g_mb_rb0 0x964 g_mb_rb1 0x968 g_mb_rb2 0x96c
    g_slcr_l108 0x970 g_slcr_l168 0x974 g_slcr_l170 0x978
    g_phase 0x24d0 g_soc_start 0x24d4 g_pmcc_alive 0x24d8
    g_mb_step 0x24dc g_mb_micro 0x24e0 g_mb_chunk 0x24e4
    g_mb_seq_sent 0x24e8 g_mb_bc 0x24ec
} {
    set v "READ_ERR"
    catch { set v [mrd $ad 1] }
    puts "$nm = $v"
}

foreach {nm ad n} {
    PM_MICRO 0x2520 96 CHUNK_PM 0x24f0 12 CHUNK_HB 0x26a0 12
    CHUNK_DT 0x2d90 12 SLCR_WIN 0x2dc0 17
} {
    set arr "READ_ERR"
    catch { set arr [mrd $ad $n] }
    puts "--- $nm ($n) ---"
    puts $arr
}

puts "--- KEY_HIST (384 = 96 micros x [100,108,10C,168]) ---"
set arr "READ_ERR"
catch { set arr [mrd 0x26d0 384] }
puts $arr

puts "--- CHUNK_KEY (48 = 12 chunks x [100,108,10C,168]) ---"
set arr "READ_ERR"
catch { set arr [mrd 0x2cd0 48] }
puts $arr

puts "--- GP0 mailbox live context (-force) ---"
foreach {nm ad} {
    seq_w 0x40000000 cmd 0x40000004 pay 0x40000008 status 0x4000000C
    seq_r 0x40000010 pl_pay 0x40000014 mb_id 0x40000018 hb_now 0x4000001C
} {
    set v "READ_ERR"
    catch { set v [mrd -force $ad 1] }
    puts "$nm = $v"
}

catch {con}
puts "V11_FORENSICS_DONE"
exit 0