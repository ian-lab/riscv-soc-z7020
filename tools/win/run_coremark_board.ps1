#=============================================================================
# run_coremark_board.ps1 - Run CoreMark on the board and collect the result
#                          over the hardware UART (CH340), in one command.
#
# Why "capture first, then flash":
#   CoreMark with ITERATIONS=700 finishes in about 11 s, starting the instant
#   the FPGA is configured. If the serial port is opened after flashing, most
#   or all of the output is lost. So this script opens the port in a background
#   job FIRST, then flashes, then waits for the "CoreMark 1.0" line and stops.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File run_coremark_board.ps1
#   powershell -ExecutionPolicy Bypass -File run_coremark_board.ps1 -Retries 3
#   powershell -ExecutionPolicy Bypass -File run_coremark_board.ps1 `
#       -BitFile $HOME/projects/riscv-soc-z7020/out/coremark.bit
#
# Exit codes: 0 = CoreMark ran, CRCs match, score computed
#             1 = setup problem (no port / flash failed)
#             2 = output captured but validation failed (CRC mismatch etc.)
#
# Notes: ASCII only (PS 5.1 would garble UTF-8 source).
#=============================================================================
param(
    [string]$BitFile = "$HOME/projects/riscv-soc-z7020/out/coremark.bit",
    [int]$Retries = 3,
    [int]$CpuMhz = 50,
    [int]$ExpectIterations = 700,
    [int]$WaitResultSeconds = 60,
    [string]$Distro = "AlmaLinux-8",
    [string]$FlashScript = ""
)

$ErrorActionPreference = "Continue"

# Resolve the companion script relative to this file, so the toolkit can live
# anywhere (repo tools/win, a mapped drive, or a UNC path).
if ($FlashScript -eq "") {
    $FlashScript = Join-Path $PSScriptRoot "flash_board.ps1"
}

$logPath  = Join-Path $env:TEMP "coremark_board_uart.log"
$stopFile = Join-Path $env:TEMP "coremark_board_stop.flag"

# ------------------------------------------------------------------ 1. port
$port = $null
$devs = Get-PnpDevice -PresentOnly -Class Ports -ErrorAction SilentlyContinue |
        Where-Object { $_.InstanceId -match 'VID_1A86&PID_7523' -and $_.Status -eq 'OK' }
foreach ($d in $devs) {
    if ($d.FriendlyName -match '\((COM\d+)\)') { $port = $matches[1]; break }
}
if (-not $port) {
    Write-Host "ERROR: CH340 serial port not found."
    Write-Host "  Available: $([System.IO.Ports.SerialPort]::GetPortNames() -join ', ')"
    Write-Host "  Check the USB-TTL adapter (JM1 wiring: FPGA R19 -> RXD, GND -> JM1-12)."
    exit 1
}
Write-Host "serial port : $port @ 115200 8N1"
Write-Host "bitstream   : $BitFile"

# ------------------------------------------- 2. start capture BEFORE flashing
Remove-Item $logPath  -Force -ErrorAction SilentlyContinue
Remove-Item $stopFile -Force -ErrorAction SilentlyContinue

$job = Start-Job -ArgumentList $port, $logPath, $stopFile -ScriptBlock {
    param($p, $log, $stop)
    $sp = New-Object System.IO.Ports.SerialPort($p, 115200, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
    $sp.ReadTimeout = 500
    $sw = New-Object System.IO.StreamWriter($log, $false)
    $sw.AutoFlush = $true
    try {
        $sp.Open()
        $sp.DiscardInBuffer()
        $buf = New-Object byte[] 4096
        $deadline = (Get-Date).AddSeconds(240)
        while (-not (Test-Path $stop) -and (Get-Date) -lt $deadline) {
            try {
                $n = $sp.Read($buf, 0, $buf.Length)
                if ($n -gt 0) {
                    $sw.Write([System.Text.Encoding]::ASCII.GetString($buf, 0, $n))
                }
            } catch [System.TimeoutException] { }
        }
    } catch {
        $sw.Write("[ERR] " + $_.Exception.Message)
    } finally {
        $sw.Close()
        if ($sp.IsOpen) { $sp.Close() }
        $sp.Dispose()
    }
}

Write-Host "capture job : started (id $($job.Id))"
Start-Sleep -Seconds 2   # let the job open the port before we touch the FPGA

# ---------------------------------------------------------------- 3. flash
$flashOk = $false
if (Test-Path $FlashScript) {
    # flash_board.ps1 prints progress with Write-Host (information stream), which
    # normal pipeline capture misses. Use 6>&1 to collect it, and trust the exit
    # code (0 = ok, 1 = failed) for the verdict.
    $flashLines = & $FlashScript -BitFile $BitFile -Retries $Retries 6>&1
    $flashCode = $LASTEXITCODE
    $flashOut = ($flashLines | Out-String)
    foreach ($line in ($flashOut -split "`r?`n")) {
        if ($line -match 'attempt|busid|FLASH_RESULT|FLASH OK|FLASH FAILED') {
            Write-Host ("  " + $line.Trim())
        }
    }
    $flashOk = ($flashCode -eq 0)
    if (-not $flashOk) {
        Write-Host ("  (flash exit code = $flashCode)")
    }
} else {
    Write-Host "ERROR: flash script not found: $FlashScript"
}

if (-not $flashOk) {
    Write-Host "flash failed, stopping capture."
    New-Item -ItemType File -Path $stopFile -Force | Out-Null
    Wait-Job $job -Timeout 15 | Out-Null
    Remove-Job $job -Force -ErrorAction SilentlyContinue
    exit 1
}

# ------------------------------- 4. wait for the CoreMark result line
Write-Host "waiting for CoreMark result (up to $WaitResultSeconds s) ..."
$deadline = (Get-Date).AddSeconds($WaitResultSeconds)
$done = $false
while ((Get-Date) -lt $deadline) {
    if (Test-Path $logPath) {
        $snapshot = Get-Content $logPath -Raw -ErrorAction SilentlyContinue
        if ($snapshot -and ($snapshot -match "CoreMark 1\.0\s*:")) { $done = $true; break }
    }
    Start-Sleep -Milliseconds 700
}
if (-not $done) { Write-Host "  result line not seen within timeout; using whatever was captured." }

New-Item -ItemType File -Path $stopFile -Force | Out-Null
Wait-Job $job -Timeout 20 | Out-Null
Remove-Job $job -Force -ErrorAction SilentlyContinue

# ---------------------------------------------------------------- 5. parse
$text = if (Test-Path $logPath) { Get-Content $logPath -Raw } else { "" }
if ($null -eq $text) { $text = "" }

Write-Host ""
Write-Host "===== raw UART output ($($text.Length) chars) ====="
Write-Output $text
Write-Host "===== end raw ====="
Write-Host ""

function Grab([string]$pattern) {
    $m = [regex]::Match($text, $pattern)
    if ($m.Success) { return $m.Groups[1].Value }
    return $null
}

$iter    = Grab 'Iterations\s*:\s*(\d+)'
$ticks   = Grab 'Total ticks\s*:\s*(\d+)'
$secs    = Grab 'Total time \(secs\)\s*:\s*([\d.]+)'
$iterSec = Grab 'Iterations/Sec\s*:\s*([\d.]+)'
$crcl    = Grab '\[0\]crclist\s*:\s*(0x[0-9a-fA-F]+)'
$crcm    = Grab '\[0\]crcmatrix\s*:\s*(0x[0-9a-fA-F]+)'
$crcs    = Grab '\[0\]crcstate\s*:\s*(0x[0-9a-fA-F]+)'
$valid   = ($text -match 'Correct operation validated')

if (-not $iterSec) {
    Write-Host "RESULT: FAIL - no CoreMark output parsed."
    Write-Host "  Check: PL configured? board 12V on? TX wired to JM1-9?"
    exit 2
}

$score = [double]$iterSec / [double]$CpuMhz

Write-Host "===== CoreMark summary ====="
Write-Host ("  Iterations      : {0}" -f $iter)
Write-Host ("  Total ticks     : {0}" -f $ticks)
Write-Host ("  Total time      : {0} s" -f $secs)
Write-Host ("  Iterations/Sec  : {0}" -f $iterSec)
Write-Host ("  CoreMark/MHz    : {0:F3}  (@ {1} MHz)" -f $score, $CpuMhz)
Write-Host ("  crclist         : {0}" -f $crcl)
Write-Host ("  crcmatrix       : {0}" -f $crcm)
Write-Host ("  crcstate        : {0}" -f $crcs)
Write-Host ("  validated       : {0}" -f $valid)

# ---------------------------------------------------------------- 6. verify
$problems = @()
if ($crcl -ne '0xe714')  { $problems += "crclist expected 0xe714, got $crcl" }
if ($crcm -ne '0x1fd7')  { $problems += "crcmatrix expected 0x1fd7, got $crcm" }
if ($crcs -ne '0x8e3a')  { $problems += "crcstate expected 0x8e3a, got $crcs" }
if (-not $valid)         { $problems += "CoreMark did not report 'Correct operation validated'" }
if ($iter -and [int]$iter -ne $ExpectIterations) {
    $problems += "Iterations is $iter, expected $ExpectIterations (bitstream built with a different -DITERATIONS?)"
}

Write-Host ""
if ($problems.Count -eq 0) {
    Write-Host ("RESULT: PASS  ->  {0} iter/s = {1:F3} CoreMark/MHz @ {2} MHz" -f $iterSec, $score, $CpuMhz)
    Write-Host ("log: {0}" -f $logPath)
    exit 0
} else {
    foreach ($p in $problems) { Write-Host ("  ! " + $p) }
    Write-Host "RESULT: FAIL"
    Write-Host ("log: {0}" -f $logPath)
    exit 2
}
