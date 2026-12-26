# p5_board_accept.ps1 - P5 DMA engine bit board acceptance (S3).
# Carrier: p5_dma.bit = P5 RTL (rv_ddr_arb/rv_dma/rv_bram_port_mux + SoC integration,
#   commit c62ecbf lineage) + firmware sw/apps/dma_demo.c.
# Firmware chain per run:
#   DMA:BOOT -> DMA:MAGIC_OK -> DMA:LAYOUT _end=xxxxxxxx -> DMA:ERRCHK status=...
#   -> DMA:ERRCHK ok -> DMA:T1/T2/T3 ... PASS (first round detail)
#   -> DMA:PROG r=.. el=..s (>=1 line, >=10 s wall-clock phase)
#   -> DMA:ROUNDS .. -> DMA:T1_MBS/T2_MBS/T3_MBS -> DMA:CPU_BASE -> DMA:SPEEDUP
#   -> DMA:PASS_ALL. Fail markers: DMA:NO_MAGIC / DMA:FAIL <why>.
# Per run: capture-first -> cold boot (fsbl_v11 magic writer) -> settle wait ->
#   adaptive UART completion poll -> .stop -> verdicts (wall delta MAGIC_OK->PASS_ALL >= 10 s).
# No A9 resume / OCM forensics / GP0 probe: those are mailbox-milestone steps (B2/B3);
# the DMA demo gates on the production magic word only.
# ASCII only (PS 5.1 ANSI rule).
param(
    [int]$Runs = 2,
    [switch]$SkipHwServerRestart,
    [string]$ExpectBitMd5 = ''
)
$WS        = '<WORKSPACE>'
$XSD       = '<VIVADO_ROOT>\bin\xsdb.bat'
$HWSRV_BAT = '<VIVADO_ROOT>\bin\hw_server.bat'
$BIT       = "$WS\p5_dma.bit"
$ELF       = "$WS\a2_win_files\fsbl_v11.elf"
$EV        = "$WS\evidence\p5_dma_$(Get-Date -Format yyyyMMdd_HHmmss)"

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
    Write-Output '=== COLD_BOOT_DONE; waiting 20 s (FSBL DDR calib + magic write + gate margin) ==='
    Start-Sleep -Seconds 20

    # adaptive UART completion poll: wait until DMA:PASS_ALL lands (or a fail marker
    # appears, or 14 x 5 s cap) so the log carries the full tail.
    $uart_done = $false
    for ($att = 0; $att -lt 14 -and -not $uart_done; $att++) {
        $u = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
        if ($null -eq $u) { $u = '' }
        if ($u.Contains('DMA:PASS_ALL')) { $uart_done = $true; break }
        if ($u.Contains('DMA:NO_MAGIC') -or $u.Contains('DMA:FAIL')) {
            Write-Output "RUN${r}_UART_FAIL_MARK_DETECTED"
            break
        }
        Start-Sleep -Seconds 5
    }
    Write-Output "RUN${r}_UART_COMPLETION=$uart_done"

    New-Item -ItemType File -Path "$LOG.stop" -Force | Out-Null
    Start-Sleep -Seconds 3

    # UART verdict: full marker chain + wall-clock delta >= 10 s (RUN_MIN_S discipline).
    $uart = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
    if ($null -eq $uart) { $uart = '' }
    $m_magic  = $uart.Contains('DMA:MAGIC_OK')
    $m_errchk = $uart.Contains('DMA:ERRCHK ok')
    $m_t1 = [bool]($uart -match 'DMA:T1 status=[0-9a-f]{8} bytes=16384 cycles=[0-9]+ crc=[0-9a-f]{8} PASS')
    $m_t2 = [bool]($uart -match 'DMA:T2 status=[0-9a-f]{8} bytes=16384 cycles=[0-9]+ crc=[0-9a-f]{8} PASS')
    $m_t3 = [bool]($uart -match 'DMA:T3 status=[0-9a-f]{8} bytes=16384 cycles=[0-9]+ crc=[0-9a-f]{8} PASS')
    $m_prog = [bool]($uart -match 'DMA:PROG r=[0-9]+ el=[0-9]+s')
    $m_rounds = [bool]($uart -match 'DMA:ROUNDS [0-9]+ el=[0-9]+s')
    $m_mbs = ([bool]($uart -match 'DMA:T1_MBS [0-9]+\.[0-9]{2} cyc=[0-9]+ bytes=[0-9]+')) -and
             ([bool]($uart -match 'DMA:T2_MBS [0-9]+\.[0-9]{2} cyc=[0-9]+ bytes=[0-9]+')) -and
             ([bool]($uart -match 'DMA:T3_MBS [0-9]+\.[0-9]{2} cyc=[0-9]+ bytes=[0-9]+'))
    $m_cpu = [bool]($uart -match 'DMA:CPU_BASE n=256 cyc=[0-9]+ mbs=[0-9]+\.[0-9]{2}')
    $m_sp  = [bool]($uart -match 'DMA:SPEEDUP t3=[0-9]+\.[0-9]{2}x')
    $m_pass = $uart.Contains('DMA:PASS_ALL')
    $uart_ok = ($m_magic -and $m_errchk -and $m_t1 -and $m_t2 -and $m_t3 -and
                $m_prog -and $m_rounds -and $m_mbs -and $m_cpu -and $m_sp -and $m_pass)
    Write-Output "RUN${r}_UART magic=$m_magic errchk=$m_errchk t1=$m_t1 t2=$m_t2 t3=$m_t3 prog=$m_prog rounds=$m_rounds mbs=$m_mbs cpu=$m_cpu sp=$m_sp pass=$m_pass"

    # Wall-clock evidence from timestamped dump: delta(PASS_ALL - MAGIC_OK) >= 10 s.
    $delta_s = -1.0
    $tsf = "$LOG.ts"
    if (Test-Path $tsf) {
        Copy-Item $tsf "$EV\run${r}_ts_dump.txt" -Force
        $t_magic = -1.0; $t_pass = -1.0
        foreach ($ln in (Get-Content $tsf)) {
            if (($t_magic -lt 0) -and ($ln -match '^\[\+([0-9]+\.?[0-9]*)\][ ]+DMA:MAGIC_OK')) { $t_magic = [double]$Matches[1] }
            if (($t_pass -lt 0) -and ($ln -match '^\[\+([0-9]+\.?[0-9]*)\][ ]+DMA:PASS_ALL')) { $t_pass = [double]$Matches[1] }
        }
        if (($t_magic -ge 0) -and ($t_pass -gt $t_magic)) { $delta_s = [math]::Round($t_pass - $t_magic, 3) }
    }
    $wallclock_ok = ($delta_s -ge 10.0)
    Write-Output "RUN${r}_WALLCLOCK_DELTA_S=$delta_s WALLCLOCK_OK=$wallclock_ok"

    # Throughput numbers for the report (no hard bands: functional verdict is CRC-based).
    $rounds = -1; $el_s = -1
    if ($uart -match 'DMA:ROUNDS ([0-9]+) el=([0-9]+)s') { $rounds = [int]$Matches[1]; $el_s = [int]$Matches[2] }
    $t1m = -1.0; $t2m = -1.0; $t3m = -1.0
    if ($uart -match 'DMA:T1_MBS ([0-9]+)\.([0-9]{2}) ') { $t1m = [double]($Matches[1] + '.' + $Matches[2]) }
    if ($uart -match 'DMA:T2_MBS ([0-9]+)\.([0-9]{2}) ') { $t2m = [double]($Matches[1] + '.' + $Matches[2]) }
    if ($uart -match 'DMA:T3_MBS ([0-9]+)\.([0-9]{2}) ') { $t3m = [double]($Matches[1] + '.' + $Matches[2]) }
    $cpum = -1.0
    if ($uart -match 'DMA:CPU_BASE n=256 cyc=[0-9]+ mbs=([0-9]+)\.([0-9]{2})') { $cpum = [double]($Matches[1] + '.' + $Matches[2]) }
    $sped = -1.0
    if ($uart -match 'DMA:SPEEDUP t3=([0-9]+)\.([0-9]{2})x') { $sped = [double]($Matches[1] + '.' + $Matches[2]) }

    $run_all = ($uart_ok -and $wallclock_ok)
    $line = "RUN$r UART=$uart_ok WALLCLOCK=$wallclock_ok DELTA=$delta_s ROUNDS=$rounds EL=$el_s T1MBPS=$t1m T2MBPS=$t2m T3MBPS=$t3m CPUMBPS=$cpum SPEEDUP=$sped ALL=$run_all"
    $summary += $line
    Write-Output $line
    Write-Output "=== RUN $r DONE $(Get-Date -Format o) ==="
}
Write-Output '=== P5 SUMMARY ==='
foreach ($s in $summary) { Write-Output $s }
[System.IO.File]::WriteAllLines("$EV\summary.txt", $summary)
$any_fail = $false
foreach ($s in $summary) { if ($s -match 'ALL=False') { $any_fail = $true } }
if ($any_fail) { Write-Output 'P5_BOARD_ACCEPT_RESULT=FAIL' } else { Write-Output 'P5_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS' }