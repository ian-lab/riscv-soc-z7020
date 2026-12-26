# b3_board_accept.ps1 - B3 production coexistence bit board acceptance.
# Carrier: mb_coremark800.bit = P4 mailbox RTL + merged firmware
#   sw/apps/mb_coremark_gate.c (magic gate -> READY broadcast -> ACK -> HB sanity)
#   + full CoreMark set (-DA3_DDR_DATA -DUART_NO_DBG_MIRROR -DITERATIONS=800
#     -DCOREMARK_PERF_COUNTERS -DMB_COREMARK_GATE).
# Expected UART chain per run:
#   HS:BOOT -> HS:MAGIC_OK -> HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1
#   -> HS:ACK seq_r=00000001 pay=41434b31 status=00000000 OK
#   -> HS:HB <h0>-><h1> LIVE -> HS:DONE -> MB:PHASE_COREMARK -> A3:MAGIC_OK
#   -> [0]crclist 0xe714 / [0]crcmatrix 0x1fd7 / [0]crcstate 0x8e3a
#   -> Correct operation validated -> Iterations/Sec in band, tick/iter in band.
# Per run: capture-first -> cold boot -> explicit A9 resume -> settle wait ->
#   adaptive forensics (BC_DONE=1 AND FORENSICS_PASS) -> adaptive UART completion
#   poll -> .stop -> GP0 force probe -> verdicts (incl. wall-clock settle delta).
# ASCII only (PS 5.1 ANSI rule).
param(
    [int]$Runs = 3,
    [switch]$SkipHwServerRestart,
    [string]$ExpectBitMd5 = ''
)
$WS        = '<WORKSPACE>'
$XSD       = '<VIVADO_ROOT>\bin\xsdb.bat'
$HWSRV_BAT = '<VIVADO_ROOT>\bin\hw_server.bat'
$BIT       = "$WS\mb_coremark800.bit"
$ELF       = "$WS\verify\fsbl_ready_v12.elf"
$EV        = "$WS\evidence\b3_mb_coremark_$(Get-Date -Format yyyyMMdd_HHmmss)"

function Get-Md5([string]$path) {
    $m = [System.Security.Cryptography.MD5]::Create()
    return [BitConverter]::ToString($m.ComputeHash([System.IO.File]::ReadAllBytes($path))).Replace('-', '')
}

if (-not (Test-Path -LiteralPath $BIT)) { Write-Output 'BIT_MISSING_ABORT'; exit 1 }
if (-not (Test-Path -LiteralPath $ELF)) { Write-Output 'ELF_MISSING_ABORT'; exit 1 }
New-Item -ItemType Directory -Path $EV -Force | Out-Null
Write-Output "EVIDENCE_DIR=$EV"
Write-Output '=== ASSET MD5 ==='
$bit_md5 = Get-Md5 $BIT
Write-Output ('BIT_MD5=' + $bit_md5)
Write-Output ('ELF_MD5=' + (Get-Md5 $ELF))
if (($ExpectBitMd5 -ne '') -and ($bit_md5 -ne $ExpectBitMd5)) {
    Write-Output 'BIT_MD5_MISMATCH_ABORT'
    exit 1
}

function Wait-HwServerUp([int]$timeout_s = 30) {
    for ($i = 0; $i -lt ($timeout_s * 5); $i++) {
        try {
            $c = New-Object Net.Sockets.TcpClient
            $c.Connect('127.0.0.1', 3121)
            $c.Close()
            return $true
        } catch { Start-Sleep -Milliseconds 200 }
    }
    return $false
}

# Ledger S10(2): hw_server freshness - kill+restart before critical runs.
if (-not $SkipHwServerRestart) {
    Write-Output '=== HW_SERVER FRESHNESS RESTART ==='
    taskkill /F /IM hw_server.exe 2>&1 | ForEach-Object { Write-Output $_ }
    Start-Sleep -Seconds 2
    if (netstat -ano | Select-String ':3121.*LISTENING') { Write-Output 'HW_SERVER_STILL_LISTENING_WARN' }
    Start-Process cmd.exe -ArgumentList '/c', ('"' + $HWSRV_BAT + '"') -WindowStyle Hidden | Out-Null
    if (Wait-HwServerUp 30) { Write-Output 'HW_SERVER_UP_CONFIRMED' } else { Write-Output 'HW_SERVER_RESTART_FAILED_ABORT'; exit 1 }
    Start-Sleep -Seconds 3
}

$summary = @()
for ($r = 1; $r -le $Runs; $r++) {
    $LOG = "$EV\run${r}_uart_com5.log"
    Write-Output "=== RUN $r START $(Get-Date -Format o) ==="
    Remove-Item "$LOG.stop" -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    # capture-first with one retry (fresh OutFile per run; script clears own flags)
    $ready = $false
    for ($try = 1; $try -le 2 -and -not $ready; $try++) {
        Start-Process powershell -WindowStyle Hidden -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',"$WS\scripts\com5_capture.ps1",'-OutFile',$LOG,'-Seconds','300'
        for ($i = 0; $i -lt 40; $i++) {
            if (Test-Path "$LOG.ready") { $ready = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $ready) { Write-Output "CAPTURE_NOT_READY try=$try (check stale <COM_PORT> holders)" }
    }
    if (-not $ready) { Write-Output "RUN${r}_CAPTURE_NOT_READY_ABORT"; exit 1 }
    Write-Output 'CAPTURE_READY_CONFIRMED'

    & $XSD "$WS\verify\a3_cold_boot.tcl" $BIT $ELF 3121 2>&1 | Tee-Object -FilePath "$EV\run${r}_coldboot.txt" | Out-Null
    & $XSD "$WS\verify\b2_resume_a9.tcl" 3121 2>&1 | Tee-Object -FilePath "$EV\run${r}_resume.txt" | Out-Null
    Write-Output '=== A9_RESUMED; waiting 45 s (settle >=6 s + FSBL tail ~9 s + CoreMark start margin) ==='
    Start-Sleep -Seconds 45

    # adaptive forensics: re-check until BC_DONE=1 AND full PASS verdict (max 4 x 20 s)
    $bc_ok = $false
    $fo_pass = $false
    for ($att = 0; $att -lt 4 -and -not $fo_pass; $att++) {
        $fo = & $XSD "$WS\verify\b2_v12_forensics.tcl" 3121 2>&1 | Out-String
        [System.IO.File]::AppendAllText("$EV\run${r}_forensics.txt", "=== ATTEMPT $att $(Get-Date -Format o) ===`r`n$fo")
        if ($fo -match 'BC_DONE=1') { $bc_ok = $true }
        if ($fo -match 'B2_V12_FORENSICS_PASS') { $fo_pass = $true }
        if (-not $fo_pass -and $att -lt 3) {
            Write-Output "FORENSICS_NOT_PASS_YET attempt=$att bc=$bc_ok wait_20s_more"
            Start-Sleep -Seconds 20
        }
    }
    Write-Output "RUN${r}_BC_OK=$bc_ok FORENSICS_PASS=$fo_pass"

    # adaptive UART completion poll: wait until the CoreMark validation line lands
    # (or gate-fail marker appears, or 90 s cap) so the log carries the full tail.
    $uart_done = $false
    for ($att = 0; $att -lt 18 -and -not $uart_done; $att++) {
        $u = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
        if ($null -eq $u) { $u = '' }
        if ($u.Contains('Correct operation validated')) { $uart_done = $true; break }
        if ($u.Contains('HS:NO_MAGIC') -or $u.Contains('HS:NO_READY')) {
            Write-Output "RUN${r}_UART_GATE_FAIL_MARK_DETECTED"
            break
        }
        Start-Sleep -Seconds 5
    }
    Write-Output "RUN${r}_UART_COMPLETION=$uart_done"

    New-Item -ItemType File -Path "$LOG.stop" -Force | Out-Null
    Start-Sleep -Seconds 3

    Write-Output "=== RUN ${r} GP0 FORCE PROBE ==="
    $pr = & $XSD "$WS\verify\b1_gp0_force_probe.tcl" 3121 2>&1 | Out-String
    [System.IO.File]::WriteAllText("$EV\run${r}_gp0_probe.txt", $pr)
    $probe_ok = $pr.Contains('PS_SIDE_SEES_BROADCAST_EXACT')
    Write-Output "RUN${r}_PROBE_OK=$probe_ok"

    # UART verdict: HS chain + phase marker + CoreMark CRC/validity/bands.
    $uart = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
    if ($null -eq $uart) { $uart = '' }
    $m_magic = $uart.Contains('HS:MAGIC_OK')
    $m_ready = $uart.Contains('HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1')
    $m_ack   = $uart.Contains('HS:ACK seq_r=00000001 pay=41434b31 status=00000000 OK')
    $m_hb    = [bool]($uart -match 'HS:HB [0-9a-fA-F]{8}->[0-9a-fA-F]{8} LIVE')
    $m_done  = $uart.Contains('HS:DONE')
    $m_phase = $uart.Contains('MB:PHASE_COREMARK')
    $m_crc   = ([bool]($uart -match '\[0\]crclist[ ]*:[ ]*0xe714')) -and
               ([bool]($uart -match '\[0\]crcmatrix[ ]*:[ ]*0x1fd7')) -and
               ([bool]($uart -match '\[0\]crcstate[ ]*:[ ]*0x8e3a'))
    $m_val   = $uart.Contains('Correct operation validated')
    $itps = -1.0; $m_itps = $false
    if ($uart -match 'Iterations/Sec[ ]*:[ ]*([0-9]+\.?[0-9]*)') {
        $itps = [double]$Matches[1]
        if (($itps -ge 50.0) -and ($itps -le 85.0)) { $m_itps = $true }
    }
    $tticks = -1.0; $titer = -1.0; $tpi = -1; $m_tpi = $false
    if ($uart -match 'Total ticks[ ]*:[ ]*([0-9]+)') { $tticks = [double]$Matches[1] }
    if ($uart -match 'Iterations[ ]+:[ ]*([0-9]+)') { $titer = [double]$Matches[1] }
    if (($tticks -gt 0) -and ($titer -gt 0)) {
        $tpi = [int]($tticks / $titer)
        if (($tpi -ge 550000) -and ($tpi -le 1050000)) { $m_tpi = $true }
    }
    $uart_ok = ($m_magic -and $m_ready -and $m_ack -and $m_hb -and $m_done -and
                $m_phase -and $m_crc -and $m_val -and $m_itps -and $m_tpi)
    Write-Output "RUN${r}_UART magic=$m_magic ready=$m_ready ack=$m_ack hb=$m_hb done=$m_done phase=$m_phase crc=$m_crc val=$m_val itps=$m_itps tpi=$m_tpi"

    # Wall-clock settle discipline evidence from timestamped dump:
    # delta(HS:READY - HS:MAGIC_OK) must be >= 6 s (settle budget ~8.1 s nominal).
    $delta_s = -1.0
    $tsf = "$LOG.ts"
    if (Test-Path $tsf) {
        Copy-Item $tsf "$EV\run${r}_ts_dump.txt" -Force
        $t_magic = -1.0; $t_ready = -1.0
        foreach ($ln in (Get-Content $tsf)) {
            if ($ln -match '^\[\+([0-9]+\.?[0-9]*)\][ ]+HS:MAGIC_OK') { $t_magic = [double]$Matches[1] }
            if ($ln -match '^\[\+([0-9]+\.?[0-9]*)\][ ]+HS:READY') { $t_ready = [double]$Matches[1] }
        }
        if (($t_magic -ge 0) -and ($t_ready -gt $t_magic)) { $delta_s = [math]::Round($t_ready - $t_magic, 3) }
    }
    $wallclock_ok = ($delta_s -ge 6.0)
    Write-Output "RUN${r}_SETTLE_WALLCLOCK_DELTA_S=$delta_s WALLCLOCK_OK=$wallclock_ok"

    $run_all = ($bc_ok -and $fo_pass -and $probe_ok -and $uart_ok -and $wallclock_ok)
    $line = "RUN$r BC=$bc_ok FO_PASS=$fo_pass PROBE=$probe_ok UART=$uart_ok ITPS=$itps TPI=$tpi WALLCLOCK=$wallclock_ok DELTA=$delta_s ALL=$run_all"
    $summary += $line
    Write-Output $line
    Write-Output "=== RUN $r DONE $(Get-Date -Format o) ==="
}
Write-Output '=== B3 SUMMARY ==='
foreach ($s in $summary) { Write-Output $s }
[System.IO.File]::WriteAllLines("$EV\summary.txt", $summary)
$any_fail = $false
foreach ($s in $summary) { if ($s -match 'ALL=False') { $any_fail = $true } }
if ($any_fail) { Write-Output 'B3_BOARD_ACCEPT_RESULT=FAIL' } else { Write-Output 'B3_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS' }
Write-Output '=== B3_BOARD_ACCEPT_ALL_RUNS_COMPLETE ==='