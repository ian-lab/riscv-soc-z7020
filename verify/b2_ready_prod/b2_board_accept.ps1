# b2_board_accept.ps1 - B2 production READY-broadcast board acceptance (ledger S10).
# Carrier decision (run 1 post-mortem): the acceptance bit MUST contain the P4
# mailbox hardware (SEG_gp0_mailbox @ GP0 0x4000_0000) AND a listening core app.
# Run 1 used a3_cache_maint800.bit (P3-1 era, commit 9338890) which predates the
# mailbox RTL -> FSBL froze at first GP0 access (step=2, chunk=0xC, AXI no-response).
# Chosen carrier: _archive\bits\mb_handshake_demo.bit (MD5 F84E3B4CEC0665684F5C34F8F46236B5,
# recorded in docs/gp0_mailbox_protocol.md S6) = B1 FINAL PASS bit; BRAM firmware
# sw/apps/mb_handshake.c: magic gate -> 150 s READY window -> VER_OK/ddr_ok print
# -> ACK {10}/{14} -> HS:DONE. Richest v1-handshake evidence for the v12 FSBL tail.
# Per run: capture-first -> cold boot -> explicit A9 resume -> settle wait ->
# adaptive forensics (BC_DONE=1 AND FORENSICS_PASS) -> .stop -> GP0 force probe
# -> UART verdict (HS markers + wall-clock settle delta >= 6 s from .ts dump).
# ASCII only (PS 5.1 ANSI rule).
param(
    [int]$Runs = 3,
    [switch]$SkipHwServerRestart
)
$WS        = '<WORKSPACE>'
$XSD       = '<VIVADO_ROOT>\bin\xsdb.bat'
$HWSRV_BAT = '<VIVADO_ROOT>\bin\hw_server.bat'
$BIT       = "$WS\_archive\bits\mb_handshake_demo.bit"
$ELF       = "$WS\verify\staging\b2_ready_build_v12\fsbl_ready_v12.elf"
$EV        = "$WS\evidence\b2_ready_prod_$(Get-Date -Format yyyyMMdd_HHmmss)"

function Get-Md5([string]$path) {
    $m = [System.Security.Cryptography.MD5]::Create()
    return [BitConverter]::ToString($m.ComputeHash([System.IO.File]::ReadAllBytes($path))).Replace('-', '')
}

if (-not (Test-Path -LiteralPath $BIT)) { Write-Output 'BIT_MISSING_ABORT'; exit 1 }
if (-not (Test-Path -LiteralPath $ELF)) { Write-Output 'ELF_MISSING_ABORT'; exit 1 }
New-Item -ItemType Directory -Path $EV -Force | Out-Null
Write-Output "EVIDENCE_DIR=$EV"
Write-Output '=== ASSET MD5 ==='
Write-Output ('BIT_MD5=' + (Get-Md5 $BIT))
Write-Output ('ELF_MD5=' + (Get-Md5 $ELF))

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
        if (-not $ready) { Write-Output "CAPTURE_NOT_READY try=$try" }
    }
    if (-not $ready) { Write-Output "RUN${r}_CAPTURE_NOT_READY_ABORT"; exit 1 }
    Write-Output 'CAPTURE_READY_CONFIRMED'

    & $XSD "$WS\verify\a3_cold_boot.tcl" $BIT $ELF 3121 2>&1 | Tee-Object -FilePath "$EV\run${r}_coldboot.txt" | Out-Null
    & $XSD "$WS\verify\b2_resume_a9.tcl" 3121 2>&1 | Tee-Object -FilePath "$EV\run${r}_resume.txt" | Out-Null
    Write-Output '=== A9_RESUMED; waiting 30 s (settle ~8.1 s nominal + handshake margin) ==='
    Start-Sleep -Seconds 30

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

    New-Item -ItemType File -Path "$LOG.stop" -Force | Out-Null
    Start-Sleep -Seconds 3

    Write-Output "=== RUN ${r} GP0 FORCE PROBE ==="
    $pr = & $XSD "$WS\verify\b1_gp0_force_probe.tcl" 3121 2>&1 | Out-String
    [System.IO.File]::WriteAllText("$EV\run${r}_gp0_probe.txt", $pr)
    $probe_ok = $pr.Contains('PS_SIDE_SEES_BROADCAST_EXACT')
    Write-Output "RUN${r}_PROBE_OK=$probe_ok"

    # UART verdict: handshake-carrier markers (this bit prints no CoreMark strings)
    $uart = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
    if ($null -eq $uart) { $uart = '' }
    $m_magic = $uart.Contains('HS:MAGIC_OK')
    $m_ready = $uart.Contains('HS:READY seq=00000001 pay=00010001 VER_OK ddr_ok=1')
    $m_ack   = $uart.Contains('HS:ACK seq_r=00000001 pay=41434b31 status=00000000 OK')
    $m_done  = $uart.Contains('HS:DONE')
    $uart_ok = ($m_magic -and $m_ready -and $m_ack -and $m_done)
    Write-Output "RUN${r}_UART magic=$m_magic ready=$m_ready ack=$m_ack done=$m_done"

    # Wall-clock settle discipline evidence from timestamped dump:
    # delta(HS:READY - HS:MAGIC_OK) must be >= 6 s (settle budget ~8.1 s nominal).
    $delta_s = -1.0
    $tsf = "$LOG.ts"
    if (Test-Path $tsf) {
        Copy-Item $tsf "$EV\run${r}_ts_dump.txt" -Force
        $t_magic = -1.0; $t_ready = -1.0
        foreach ($ln in (Get-Content $tsf)) {
            if ($ln -match '^\[\+([0-9]+\.?[0-9]*)\]\s*HS:MAGIC_OK') { $t_magic = [double]$Matches[1] }
            if ($ln -match '^\[\+([0-9]+\.?[0-9]*)\]\s*HS:READY') { $t_ready = [double]$Matches[1] }
        }
        if (($t_magic -ge 0) -and ($t_ready -gt $t_magic)) { $delta_s = [math]::Round($t_ready - $t_magic, 3) }
    }
    $wallclock_ok = ($delta_s -ge 6.0)
    Write-Output "RUN${r}_SETTLE_WALLCLOCK_DELTA_S=$delta_s WALLCLOCK_OK=$wallclock_ok"

    $run_all = ($bc_ok -and $fo_pass -and $probe_ok -and $uart_ok -and $wallclock_ok)
    $line = "RUN$r BC=$bc_ok FO_PASS=$fo_pass PROBE=$probe_ok UART=$uart_ok WALLCLOCK=$wallclock_ok DELTA=$delta_s ALL=$run_all"
    $summary += $line
    Write-Output $line
    Write-Output "=== RUN $r DONE $(Get-Date -Format o) ==="
}
Write-Output '=== B2 SUMMARY ==='
foreach ($s in $summary) { Write-Output $s }
[System.IO.File]::WriteAllLines("$EV\summary.txt", $summary)
$any_fail = $false
foreach ($s in $summary) { if ($s -match 'ALL=False') { $any_fail = $true } }
if ($any_fail) { Write-Output 'B2_BOARD_ACCEPT_RESULT=FAIL' } else { Write-Output 'B2_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS' }
Write-Output '=== B2_BOARD_ACCEPT_ALL_RUNS_COMPLETE ==='