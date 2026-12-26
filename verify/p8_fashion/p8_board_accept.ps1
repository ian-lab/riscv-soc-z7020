# p8_board_accept.ps1 - P8 Fashion-MNIST UART CNN board acceptance.
# Bit: p8_fashion.bit = SoC + rv_cnn + firmware sw/apps/cnn_uart_recog.c -DFASHION_MODEL
#   (fashion weights blob 9200 B + built-in fashion vectors, labels 9,2,1,1,1,4,6,5,7,4).
# Per run flow (<COM_PORT> port ownership is sequential, never shared):
#   Phase A capture-first: com5_capture.ps1 background -> xsdb cold boot -> poll log
#     for banner markers (P8 FASHION CNN RECOG / WT_CNT=9200/9200 / READY:) -> stop flag.
#   Phase B stimulus: cnn_uart_send.ps1 -Mode selftest -ExpectLabels <fashion> -> 10/10.
#   Phase C sampling (optional): t10k fashion raw frames vs manifest true labels,
#     hit rate recorded honestly (no hard threshold per plan).
# Acceptance: >=2 independent runs, each banner ok + selftest 10/10.
param(
    [int]$Runs = 2,
    [switch]$SkipHwServerRestart,
    [string]$ExpectBitMd5 = 'D5A4751878C83AD9971692A1E35EF291',
    [int]$SampleCount = 20,
    [string]$SamplingDir = '<WORKSPACE>/.workbuddy/p8_staging/sampling'
)
$WS        = '<WORKSPACE>'
$XSD       = '<VIVADO_ROOT>/bin/xsdb.bat'
$HWSRV_BAT = '<VIVADO_ROOT>/bin/hw_server.bat'
$SEND      = "$WS/scripts/cnn_uart_send.ps1"
$BIT       = "$WS/p8_fashion.bit"
$ELF       = "$WS/a2_win_files/fsbl_v11.elf"
$EV        = "$WS/evidence/p8_fashion_$(Get-Date -Format yyyyMMdd_HHmmss)"
$FASHION_LABELS = '9,2,1,1,1,4,6,5,7,4'

function Get-Md5([string]$path) {
    $m = [System.Security.Cryptography.MD5]::Create()
    return [BitConverter]::ToString($m.ComputeHash([System.IO.File]::ReadAllBytes($path))).Replace('-', '')
}

if (-not (Test-Path -LiteralPath $BIT)) { Write-Output 'BIT_MISSING_ABORT'; exit 1 }
if (-not (Test-Path -LiteralPath $ELF)) { Write-Output 'ELF_MISSING_ABORT'; exit 1 }
if (-not (Test-Path -LiteralPath $SEND)) { Write-Output 'SENDER_MISSING_ABORT'; exit 1 }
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

# Sampling manifest (idx,label) prepared by p8_sampling_prep.py
$manifest = @()
if ($SampleCount -gt 0) {
    $mpath = Join-Path $SamplingDir 'manifest.csv'
    if (-not (Test-Path -LiteralPath $mpath)) { Write-Output 'MANIFEST_MISSING_ABORT'; exit 1 }
    $lines = Get-Content $mpath | Select-Object -Skip 1
    foreach ($ln in $lines) {
        $parts = $ln.Split(',')
        if ($parts.Count -ge 2) { $manifest += ,@([int]$parts[0], [int]$parts[1]) }
        if ($manifest.Count -ge $SampleCount) { break }
    }
    Write-Output ('SAMPLING_N=' + $manifest.Count)
}

function Invoke-Sender([string[]]$senderArgs) {
    # Run the UART sender with retry on port-open race; returns combined output.
    $out = ''
    for ($att = 1; $att -le 3; $att++) {
        $out = & powershell.exe -NoProfile -ExecutionPolicy Bypass -File $SEND @senderArgs 2>&1 | Out-String
        if ($out -match 'PORT_OPEN_FAIL') { Start-Sleep -Milliseconds 1500; continue }
        return $out
    }
    return $out
}

$summary = @()
for ($r = 1; $r -le $Runs; $r++) {
    Write-Output "=== RUN $r START $(Get-Date -Format o) ==="
    $LOG = "$EV/run${r}_uart_com5.log"
    Remove-Item "$LOG.stop", "$LOG.ready" -ErrorAction SilentlyContinue
    Start-Sleep -Seconds 2

    # ---- Phase A: capture-first boot banner ----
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
    Write-Output 'COLD_BOOT_RETURNED'

    $banner_ok = $false
    for ($att = 0; $att -lt 12 -and -not $banner_ok; $att++) {
        $u = Get-Content $LOG -Raw -ErrorAction SilentlyContinue
        if ($null -eq $u) { $u = '' }
        if (($u.Contains('P8 FASHION CNN RECOG')) -and ($u.Contains('WT_CNT=9200/9200')) -and ($u.Contains('READY:'))) { $banner_ok = $true; break }
        Start-Sleep -Seconds 5
    }
    Write-Output "RUN${r}_BANNER_OK=$banner_ok"
    New-Item -ItemType File -Path "$LOG.stop" -Force | Out-Null
    Start-Sleep -Seconds 3

    # ---- Phase B: built-in selftest T0..T9 vs fashion labels ----
    $st_out = Invoke-Sender @('-Mode', 'selftest', '-ExpectLabels', $FASHION_LABELS)
    $st_out | Out-File -FilePath "$EV/run${r}_selftest.txt" -Encoding ascii
    Write-Output $st_out.Trim()
    $st_pass = 0
    if ($st_out -match 'SELFTEST_SUMMARY ([0-9]+)/10') { $st_pass = [int]$Matches[1] }
    $st_ok = ($st_pass -eq 10)
    Write-Output "RUN${r}_SELFTEST=$st_pass/10 ok=$st_ok"

    # ---- Phase C: t10k sampling (informational hit rate) ----
    $hits = 0; $sent = 0
    if ($manifest.Count -gt 0) {
        $samp_lines = @()
        foreach ($entry in $manifest) {
            $idx = $entry[0]; $tru = $entry[1]
            $rawp = Join-Path $SamplingDir ('img_' + $idx.ToString('00000') + '.raw')
            if (-not (Test-Path -LiteralPath $rawp)) { $samp_lines += ('IMG idx=' + $idx + ' RAW_MISSING'); continue }
            $o = Invoke-Sender @('-Mode', 'image', '-Path', $rawp)
            $pred = -1
            if ($o -match 'IMAGE_RESULT pred=([0-9]+)') { $pred = [int]$Matches[1] }
            $mark = 'MISS'
            if ($pred -eq $tru) { $mark = 'HIT'; $hits++ }
            $sent++
            $line = ('IMG idx=' + $idx + ' true=' + $tru + ' pred=' + $pred + ' ' + $mark)
            $samp_lines += $line
            Write-Output $line
        }
        $samp_lines | Out-File -FilePath "$EV/run${r}_sampling.txt" -Encoding ascii
        Write-Output ("RUN${r}_SAMPLING hits=$hits/$sent")
    }

    $run_all = ($banner_ok -and $st_ok)
    $rate = -1.0
    if ($sent -gt 0) { $rate = [math]::Round(100.0 * $hits / $sent, 1) }
    $line = "RUN$r BANNER=$banner_ok SELFTEST=$st_pass/10 SAMPLE_HITS=$hits/$sent RATE=$rate ALL=$run_all"
    $summary += $line
    Write-Output $line
    Write-Output "=== RUN $r DONE $(Get-Date -Format o) ==="
}
Write-Output '=== P8 SUMMARY ==='
foreach ($s in $summary) { Write-Output $s }
[System.IO.File]::WriteAllLines("$EV/summary.txt", $summary)
$any_fail = $false
foreach ($s in $summary) { if ($s -match 'ALL=False') { $any_fail = $true } }
if ($any_fail) { Write-Output 'P8_BOARD_ACCEPT_RESULT=FAIL' } else { Write-Output 'P8_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS' }
Write-Output '=== P8_BOARD_ACCEPT_COMPLETE ==='
