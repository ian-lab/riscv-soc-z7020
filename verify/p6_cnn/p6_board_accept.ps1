# p6_board_accept.ps1 - P6 hardware CNN accelerator board acceptance.
# Bit: p6_cnn.bit = SoC with rv_cnn (window 0xF000_0080..0xFF) + firmware
#   sw/apps/cnn_hw_demo.c (load weights blob -> per image load px>>1 -> GO ->
#   poll -> read CYCLES/LOGIT; verify vs board-measured SW golden logits).
# Expected UART chain per run:
#   === P6 HW CNN DEMO (rv_cnn @50MHz) ===
#   weights loaded: WT_CNT=9200/9200
#   case  0..9: label=<l> pred=<l> OK dev<=<0|1> cyc=332446 hw=<10 ints>
#   argmax+tolerance(dev<=1): 10/10 pass, bad=0
#   determinism: CYCLES equal across images: YES (332446, tb budget 332446)
#   speedup: <~14>x engine-only, <~12>x end-to-end
#   RUN_PASS -> CNN_HW_DONE
# Per run: capture-first -> cold boot (fsbl_v11 vehicle; demo needs no DDR/magic)
#   -> adaptive UART completion poll -> .stop -> verdicts.
# Acceptance: >=2 independent runs, each 10/10 argmax + dev<=1 + det YES + cyc exact.
# ASCII only (PS 5.1 ANSI rule). Forward slashes in paths (PS-safe, no backslash noise).
param(
    [int]$Runs = 2,
    [switch]$SkipHwServerRestart,
    [string]$ExpectBitMd5 = ''
)
$WS        = '<WORKSPACE>'
$XSD       = '<VIVADO_ROOT>/bin/xsdb.bat'
$HWSRV_BAT = '<VIVADO_ROOT>/bin/hw_server.bat'
$BIT       = "$WS/p6_cnn.bit"
$ELF       = "$WS/a2_win_files/fsbl_v11.elf"
$EV        = "$WS/evidence/p6_cnn_$(Get-Date -Format yyyyMMdd_HHmmss)"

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
    Start-Process cmd.exe -ArgumentList '/c', $HWSRV_BAT -WindowStyle Hidden | Out-Null
    if (Wait-HwServerUp 30) { Write-Output 'HW_SERVER_UP_CONFIRMED' } else { Write-Output 'HW_SERVER_RESTART_FAILED_ABORT'; exit 1 }
    Start-Sleep -Seconds 3
}

$summary = @()
for ($r = 1; $r -le $Runs; $r++) {
    $LOG = "$EV/run${r}_uart_com5.log"
    Write-Output "=== RUN $r START $(Get-Date -Format o) ==="
    Remove-Item "$LOG.stop" -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    # capture-first with one retry (fresh OutFile per run; script clears own flags)
    $ready = $false
    $cap_ps1 = Join-Path $WS 'scripts/com5_capture.ps1'
    for ($try = 1; $try -le 2 -and -not $ready; $try++) {
        Start-Process powershell -WindowStyle Hidden -ArgumentList @('-NoProfile', '-ExecutionPolicy', 'Bypass', '-File', $cap_ps1, '-OutFile', $LOG, '-Seconds', '180')
        for ($i = 0; $i -lt 40; $i++) {
            if (Test-Path "$LOG.ready") { $ready = $true; break }
            Start-Sleep -Milliseconds 500
        }
        if (-not $ready) { Write-Output "CAPTURE_NOT_READY try=$try (check stale <COM_PORT> holders)" }
    }
    if (-not $ready) { Write-Output "RUN${r}_CAPTURE_NOT_READY_ABORT"; exit 1 }
    Write-Output 'CAPTURE_READY_CONFIRMED'

    & $XSD "$WS/verify/a3_cold_boot.tcl" $BIT $ELF 3121 2>&1 | Tee-Object -FilePath "$EV/run${r}_coldboot.txt" | Out-Null
    Write-Output '=== COLD_BOOT_RETURNED; firmware has no DDR dependency, output should be complete ==='
    Start-Sleep -Seconds 5

    # adaptive UART completion poll: wait until CNN_HW_DONE lands (cap 60 s)
    $uart_done = $false
    for ($att = 0; $att -lt 12 -and -not $uart_done; $att++) {
        $u = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
        if ($null -eq $u) { $u = '' }
        if ($u.Contains('CNN_HW_DONE')) { $uart_done = $true; break }
        Start-Sleep -Seconds 5
    }
    Write-Output "RUN${r}_UART_COMPLETION=$uart_done"

    New-Item -ItemType File -Path "$LOG.stop" -Force | Out-Null
    Start-Sleep -Seconds 3

    # verdict parsing
    $uart = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
    if ($null -eq $uart) { $uart = '' }
    $m_wt   = $uart.Contains('WT_CNT=9200/9200')
    $cases  = [regex]::Matches($uart, 'case\s+(\d+): label=(\d+) pred=(\d+) (\w+) dev<=(\d+) cyc=(\d+) hw=')
    $n_case = $cases.Count
    $all_ok = ($n_case -eq 10)
    $cyc_set = @()
    foreach ($mm in $cases) {
        if (($mm.Groups[3].Value -ne $mm.Groups[2].Value) -or ([int]$mm.Groups[5].Value -gt 1)) { $all_ok = $false }
        $cyc_set += [int]$mm.Groups[6].Value
    }
    $det_exact = $false
    if ($n_case -eq 10) {
        $uniq = @($cyc_set | Select-Object -Unique)
        $det_exact = ($uniq.Count -eq 1) -and ($uniq[0] -eq 332446)
    }
    $m_agg  = $uart.Contains('argmax+tolerance(dev<=1): 10/10 pass, bad=0')
    $m_detl = $uart.Contains('CYCLES equal across images: YES (332446')
    $m_pass = $uart.Contains('RUN_PASS') -and (-not $uart.Contains('RUN_FAIL'))
    $m_done = $uart.Contains('CNN_HW_DONE')
    $sp = -1.0; $m_sp = $false
    if ($uart -match 'speedup:\s*([0-9]+\.?[0-9]*)x engine-only') {
        $sp = [double]$Matches[1]
        if (($sp -ge 10.0) -and ($sp -le 20.0)) { $m_sp = $true }
    }
    $uart_ok = ($m_wt -and $all_ok -and $det_exact -and $m_agg -and $m_detl -and $m_pass -and $m_done -and $m_sp)
    Write-Output "RUN${r}_UART wt=$m_wt cases=$n_case all_ok=$all_ok det_exact=$det_exact agg=$m_agg detl=$m_detl pass=$m_pass done=$m_done sp=$sp band=$m_sp"

    $run_all = $uart_ok
    $line = "RUN$r CASES=$n_case OK=$all_ok DET=$det_exact UART=$uart_ok SPEEDUP=$sp ALL=$run_all"
    $summary += $line
    Write-Output $line
    Write-Output "=== RUN $r DONE $(Get-Date -Format o) ==="
}
Write-Output '=== P6 SUMMARY ==='
foreach ($s in $summary) { Write-Output $s }
[System.IO.File]::WriteAllLines("$EV/summary.txt", $summary)
$any_fail = $false
foreach ($s in $summary) { if ($s -match 'ALL=False') { $any_fail = $true } }
if ($any_fail) { Write-Output 'P6_BOARD_ACCEPT_RESULT=FAIL' } else { Write-Output 'P6_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS' }
Write-Output '=== P6_BOARD_ACCEPT_COMPLETE ==='
