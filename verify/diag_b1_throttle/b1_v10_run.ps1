# b1_v10_run.ps1 - ADAPTIVE episode-catch orchestration (v11 ELF).
# Logic: boot -> anchor snapshot#0 -> wait ~30 s -> if HS:DONE already in log
# = FAST run (no episode): final snapshot, report. If NOT done at ~T+55 s the
# FSBL is likely mid-episode: KILL hw_server NOW so the down-window overlaps
# the ongoing episode -> observe <=360 s -> restart -> snapshot#1 -> compare.
# Reuses mb_diag_tlm2.bit (app hex unchanged since v8). ASCII only.
param([int]$Iter = 1)
$WS = '<WORKSPACE>'
$LOG = Join-Path $WS ('evidence\b1_v10_iter{0}_com5.log' -f $Iter)
$BIT = Join-Path $WS 'mb_diag_tlm2.bit'
$ELF = Join-Path $WS 'verify\fsbl_ready_v11.elf'
$XSDB = '<VIVADO_ROOT>\bin\xsdb.bat'
$HWSRV_BAT = '<VIVADO_ROOT>\bin\hw_server.bat'

if (-not (Test-Path $BIT)) { Write-Output 'BIT_MISSING_ABORT'; exit 1 }
if (-not (Test-Path $ELF)) { Write-Output 'ELF_MISSING_ABORT'; exit 1 }
foreach ($suffix in @('.stop', '.ready', '.ts')) {
    if (Test-Path ($LOG + $suffix)) { Remove-Item ($LOG + $suffix) -Force }
}
$FORE = Join-Path $WS ('evidence\b1_v10_iter{0}_forensics.txt' -f $Iter)
if (Test-Path $FORE) { Remove-Item $FORE -Force }

Start-Process powershell.exe -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-File',(Join-Path $WS 'scripts\com5_capture.ps1'),'-OutFile',$LOG,'-Seconds','540' -WindowStyle Hidden | Out-Null
$ready = "$LOG.ready"
for ($i=0; $i -lt 40; $i++) { if (Test-Path $ready) { break }; Start-Sleep -Milliseconds 500 }
if (-not (Test-Path $ready)) { Write-Output 'CAPTURE_NOT_READY_ABORT'; exit 1 }
Write-Output 'CAPTURE_READY_CONFIRMED'

& $XSDB (Join-Path $WS 'verify\a3_cold_boot.tcl') $BIT $ELF 3121
Write-Output '=== XSDB_RETURNED ==='

Write-Output '=== ANCHOR SNAPSHOT#0 ==='
$o = & $XSDB (Join-Path $WS 'verify\b1_v11_forensics.tcl') 3121 2>&1 | Out-String
[System.IO.File]::AppendAllText($FORE, "=== ANCHOR SNAPSHOT#0 ===`r`n" + $o)
Write-Output $o

# give a fast run time to finish (~27 s to DONE from capture start)
Start-Sleep -Seconds 30
$txt = ''
if (Test-Path $LOG) { $txt = Get-Content $LOG -Raw -ErrorAction SilentlyContinue }

if ($txt -match 'HS:DONE') {
    Write-Output 'VERDICT_FAST_NO_EPISODE'
    Write-Output '=== FINAL SNAPSHOT (server up) ==='
    $o = & $XSDB (Join-Path $WS 'verify\b1_v11_forensics.tcl') 3121 2>&1 | Out-String
    [System.IO.File]::AppendAllText($FORE, "=== FINAL SNAPSHOT (server up) ===`r`n" + $o)
    Write-Output $o
} else {
    Write-Output 'EPISODE_SUSPECTED_KILLING_HW_SERVER'
    taskkill /F /IM hw_server.exe 2>&1 | ForEach-Object { Write-Output $_ }
    Start-Sleep -Seconds 2
    $still = netstat -ano | Select-String ':3121.*LISTENING'
    if ($still) { Write-Output 'HW_SERVER_STILL_LISTENING_WARN' } else { Write-Output 'HW_SERVER_DOWN_CONFIRMED' }
    Write-Output ("KILL_TIME={0:HH:mm:ss}" -f (Get-Date))

    $deadline = (Get-Date).AddSeconds(360)
    $done = $false
    $tick = 0
    while ((Get-Date) -lt $deadline) {
        Start-Sleep -Seconds 15
        $tick++
        if (($tick % 4) -eq 0) {
            $n = 0
            if (Test-Path $LOG) { $n = @(Select-String -Path $LOG -Pattern 'V7:C' -ErrorAction SilentlyContinue).Count }
            Write-Output ("OBS_STATUS t={0}s v7_lines={1}" -f ($tick*15), $n)
        }
        if (Test-Path $LOG) {
            $t2 = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
            if ($t2 -match 'HS:DONE') { $done = $true; break }
        }
    }
    Write-Output "OBSERVATION_END done=$done"

    Write-Output '=== RESTARTING HW_SERVER ==='
    Start-Process cmd.exe -ArgumentList '/c', ('"' + $HWSRV_BAT + '"') -WindowStyle Hidden | Out-Null
    $up = $false
    for ($i=0; $i -lt 30; $i++) {
        Start-Sleep -Seconds 1
        try {
            $c = New-Object Net.Sockets.TcpClient
            $c.Connect('127.0.0.1', 3121)
            $c.Close()
            $up = $true
            break
        } catch { Start-Sleep -Milliseconds 200 }
    }
    if ($up) { Write-Output 'HW_SERVER_UP_CONFIRMED' } else { Write-Output 'HW_SERVER_RESTART_FAILED' }

    Write-Output '=== SNAPSHOT#1 (down-window delta) ==='
    $o = & $XSDB (Join-Path $WS 'verify\b1_v11_forensics.tcl') 3121 2>&1 | Out-String
    [System.IO.File]::AppendAllText($FORE, "=== SNAPSHOT#1 (down-window delta) ===`r`n" + $o)
    Write-Output $o
}

Start-Sleep -Seconds 2
New-Item -ItemType File -Path "$LOG.stop" -Force | Out-Null
Start-Sleep -Seconds 2

Write-Output '=== CAPTURE LOG ==='
Get-Content $LOG -ErrorAction SilentlyContinue
Write-Output '=== TIMESTAMPS ==='
Get-Content "$LOG.ts" -ErrorAction SilentlyContinue
Write-Output 'V10_RUN_ORCHESTRATION_DONE'