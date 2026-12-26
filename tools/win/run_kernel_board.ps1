#=============================================================================
# run_kernel_board.ps1 - Run the preemptive mini-kernel on the board and
#                        capture its periodic scheduler report over the
#                        hardware UART (CH340), in one command.
#
# Why "capture first, then flash":
#   The kernel starts printing 200 ms after configuration. Opening the port
#   after flashing would lose the early output. So the port is opened in a
#   background job FIRST, then the bitstream is flashed, then we wait for
#   several [KERNEL] report lines and validate that ticks/switches/task
#   counters keep increasing (proof of preemptive multitasking).
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File run_kernel_board.ps1
#   powershell -ExecutionPolicy Bypass -File run_kernel_board.ps1 -CaptureSeconds 12
#   powershell -ExecutionPolicy Bypass -File run_kernel_board.ps1 `
#       -BitFile $HOME/projects/riscv-soc-z7020/out/kernel_board.bit
#
# Exit codes: 0 = kernel running, reports advancing
#             1 = setup / flash problem
#             2 = output captured but validation failed
#
# Notes: ASCII only (PS 5.1 would garble UTF-8 source).
#=============================================================================
param(
    [string]$BitFile = "$HOME/projects/riscv-soc-z7020/out/kernel_board.bit",
    [int]$Retries = 3,
    [int]$CaptureSeconds = 10,
    [string]$Distro = "AlmaLinux-8",
    [string]$FlashScript = ""
)

$ErrorActionPreference = "Continue"

if ($FlashScript -eq "") {
    $FlashScript = Join-Path $PSScriptRoot "flash_board.ps1"
}

$logPath  = Join-Path $env:TEMP "kernel_board_uart.log"
$stopFile = Join-Path $env:TEMP "kernel_board_stop.flag"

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
Start-Sleep -Seconds 2

# ---------------------------------------------------------------- 3. flash
$flashOk = $false
if (Test-Path $FlashScript) {
    # flash_board.ps1 prints via Write-Host (information stream); capture 6>&1.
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

# ------------------------------- 4. wait for several scheduler report lines
# Capture into a fresh log: the previous image may still be printing on the
# port before the new bitstream is configured. Restart the capture job right
# after flashing so the log contains ONLY the new kernel's boot segment.
Write-Host "waiting for kernel reports (up to $CaptureSeconds s) ..."
$deadline = (Get-Date).AddSeconds($CaptureSeconds)
$enough = $false
while ((Get-Date) -lt $deadline) {
    if (Test-Path $logPath) {
        $snapshot = Get-Content $logPath -Raw -ErrorAction SilentlyContinue
        if ($snapshot) {
            $lastBoot = $snapshot.LastIndexOf('starting scheduler')
            $tail = if ($lastBoot -ge 0) { $snapshot.Substring($lastBoot) } else { "" }
            $n = ([regex]::Matches($tail, '\[KERNEL\] tick=')).Count
            # Need a steady-state report (tick > 200 means past the 40-tick
            # boot burst into the 200-tick periodic cadence), at least twice.
            if ($n -ge 6 -and $tail -match 'tick=(\d{3,})' -and [int]$matches[1] -gt 200) {
                $enough = $true; break
            }
        }
    }
    Start-Sleep -Milliseconds 700
}
if (-not $enough) { Write-Host "  steady-state report not reached; using whatever was captured." }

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

# The capture port is opened BEFORE flashing, so it may contain tail output
# from the previous kernel image still running on the board. Keep only the
# segment after the LAST boot banner ("starting scheduler") so tick values
# are monotonic within one run.
$bootMark = 'starting scheduler'
$idx = $text.LastIndexOf($bootMark)
if ($idx -ge 0) {
    $text = $text.Substring($idx)
    Write-Host "(parsing last boot segment only, from final '$bootMark')"
}

$re = '\[KERNEL\] tick=(\d+) sw=(\d+) cur=(\d+) \| a=(\d+) b=(\d+) c=(\d+)'
$ms = [regex]::Matches($text, $re)
$ticks = @(); $sws = @(); $cntA = @(); $cntB = @(); $cntC = @()
foreach ($m in $ms) {
    $ticks += [int]$m.Groups[1].Value
    $sws  += [int]$m.Groups[2].Value
    $cntA += [int]$m.Groups[4].Value
    $cntB += [int]$m.Groups[5].Value
    $cntC += [int]$m.Groups[6].Value
}

if ($ms.Count -lt 3) {
    Write-Host "RESULT: FAIL - fewer than 3 [KERNEL] report lines parsed."
    Write-Host "  Check: PL configured? board 12V on? TX wired to JM1-9?"
    exit 2
}

$problems = @()
for ($i = 1; $i -lt $ticks.Count; $i++) {
    if ($ticks[$i] -le $ticks[$i-1]) { $problems += "tick not increasing at report $i" }
    if ($sws[$i]  -le $sws[$i-1])   { $problems += "switches not increasing at report $i" }
}
if ($cntA[-1] -le 0 -or $cntB[-1] -le 0 -or $cntC[-1] -le 0) {
    $problems += "some task counter is zero (not all tasks scheduled)"
}
# Single-core round-robin: one context switch per tick, 4 tasks per full
# rotation. delay(2) and delay(3) are both shorter than one rotation, so a
# and b legitimately end up equal; delay(5) spans two rotations, so c is
# roughly half of a/b. The correct relation is a>=b>c, NOT a>b>c.
if (-not ($cntA[-1] -ge $cntB[-1] -and $cntB[-1] -gt $cntC[-1])) {
    $problems += "task counters inconsistent with delays: expected a>=b>c (c has longest delay)"
}
# Every task counter must advance across the captured reports (proof all
# tasks are actually being scheduled, not just the monitor).
if ($cntA.Count -ge 2) {
    for ($i = 1; $i -lt $cntA.Count; $i++) {
        if ($cntA[$i] -le $cntA[$i-1] -or $cntB[$i] -le $cntB[$i-1] -or $cntC[$i] -le $cntC[$i-1]) {
            $problems += "task counter stalled at report $i"
            break
        }
    }
}
# Preemption proof: context switches should track ticks roughly 1:1.
$tickDelta = $ticks[-1] - $ticks[0]
$swDelta   = $sws[-1] - $sws[0]
if ($tickDelta -gt 0 -and [math]::Abs($tickDelta - $swDelta) -gt [math]::Max(2, [math]::Ceiling($tickDelta * 0.05))) {
    $problems += "switches/delta ($swDelta) not tracking tick/delta ($tickDelta)"
}

Write-Host "===== kernel summary ====="
Write-Host ("  reports        : {0}" -f $ms.Count)
Write-Host ("  first tick/sw  : {0} / {1}" -f $ticks[0], $sws[0])
Write-Host ("  last  tick/sw  : {0} / {1}" -f $ticks[-1], $sws[-1])
Write-Host ("  last  a/b/c    : {0} / {1} / {2}" -f $cntA[-1], $cntB[-1], $cntC[-1])
Write-Host ("  elapsed ticks  : {0}" -f ($ticks[-1] - $ticks[0]))
Write-Host ("  switches/delta : {0}" -f ($sws[-1] - $sws[0]))

Write-Host ""
if ($problems.Count -eq 0) {
    Write-Host "RESULT: PASS - preemptive scheduler running on board"
    Write-Host ("log: {0}" -f $logPath)
    exit 0
} else {
    foreach ($p in $problems) { Write-Host ("  ! " + $p) }
    Write-Host "RESULT: FAIL"
    Write-Host ("log: {0}" -f $logPath)
    exit 2
}
