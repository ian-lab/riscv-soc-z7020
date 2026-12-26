#=============================================================================
# flash_board.ps1 - One-shot JTAG flash for MicroZus XC7Z020 (Windows side)
#
# Orchestrates the full golden flow:
#   1. locate the 0403:6014 device busid (changes after every reboot!)
#   2. usbipd detach + attach  -> resets the FTDI chip
#   3. run the WSL script which does clean/start/scan/program in one session
#   4. retry the whole sequence if Adept init lost the race
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File flash_board.ps1
#   powershell -ExecutionPolicy Bypass -File flash_board.ps1 -BitFile $HOME/projects/riscv-soc-z7020/out/foo.bit
#   powershell -ExecutionPolicy Bypass -File flash_board.ps1 -Retries 5
#
# Notes:
#   - attach/detach normally do NOT need admin; bind does.
#   - ASCII only on purpose: PowerShell 5.1 would garble UTF-8 source.
#=============================================================================
param(
    [string]$BitFile = "",
    [int]$Retries = 3,
    [string]$Distro = "AlmaLinux-8",
    [string]$WslScript = "$HOME/projects/riscv-soc-z7020/fpga/scripts/flash_board.sh",
    [switch]$Verify,
    [int]$VerifySeconds = 5
)

$ErrorActionPreference = "Continue"
$usbipd = "C:\Program Files\usbipd-win\usbipd.exe"

if (-not (Test-Path $usbipd)) {
    Write-Host "ERROR: usbipd.exe not found at $usbipd"
    exit 1
}

function Get-JtagBusId {
    $out = & $usbipd list 2>&1 | Out-String
    foreach ($line in ($out -split "`r?`n")) {
        if ($line -match '^\s*(\d+-\d+)\s+0403:6014') { return $matches[1] }
    }
    return $null
}

function Reset-UsbipAttachment([string]$busid) {
    & $usbipd detach --busid $busid *> $null
    Start-Sleep -Seconds 2
    & $usbipd attach --wsl --busid $busid *> $null
    Start-Sleep -Seconds 3
}

$succeeded = $false
for ($i = 1; $i -le $Retries; $i++) {
    Write-Host ""
    Write-Host "===== attempt $i / $Retries ====="

    $busid = Get-JtagBusId
    if (-not $busid) {
        Write-Host "JTAG device 0403:6014 not found in usbipd list."
        Write-Host "  -> check cable / run as admin: usbipd bind --busid <id>"
        Start-Sleep -Seconds 3
        continue
    }
    Write-Host "busid = $busid"

    # Attempt 1: leave the usbip attachment alone (highest observed success rate).
    # Attempt 2+: detach/attach to reset the FTDI chip, then let it settle longer.
    if ($i -gt 1) {
        Write-Host "resetting usbip attachment ..."
        Reset-UsbipAttachment $busid
        Start-Sleep -Seconds 4
    }

    $wslArgs = @("-d", $Distro, "-u", "root", "--", "bash", $WslScript)
    if ($BitFile -ne "") { $wslArgs += $BitFile }

    # Redirect ALL streams to a file: wsl.exe writes harmless "Killed" notices to
    # stderr, and PowerShell 5.1 would otherwise wrap them as NativeCommandError
    # and swallow the real output.
    $logPath = Join-Path $env:TEMP "flash_board_run.log"
    if (Test-Path $logPath) { Remove-Item $logPath -Force -ErrorAction SilentlyContinue }
    & wsl @wslArgs *> $logPath
    $out = if (Test-Path $logPath) { Get-Content $logPath -Raw } else { "" }
    if ($null -eq $out) { $out = "" }

    # Show only the meaningful lines
    foreach ($line in ($out -split "`r?`n")) {
        if ($line -match 'BITFILE|ADEPT_SEGMENTS|JTAG_CHAIN|target:|select fail|fpga -f fail|FLASH_RESULT|not visible') {
            Write-Host $line.Trim()
        }
    }

    if ($out -match "FLASH_RESULT: OK") {
        $succeeded = $true
        break
    }
    Start-Sleep -Seconds 2
}

Write-Host ""
if ($succeeded) {
    Write-Host "===== FLASH OK ====="

    if ($Verify) {
        Write-Host ""
        Write-Host "----- verifying UART (CH340) -----"
        $port = $null
        $devs = Get-PnpDevice -PresentOnly -Class Ports -ErrorAction SilentlyContinue |
                Where-Object { $_.InstanceId -match 'VID_1A86&PID_7523' -and $_.Status -eq 'OK' }
        foreach ($d in $devs) {
            if ($d.FriendlyName -match '\((COM\d+)\)') { $port = $matches[1]; break }
        }
        if (-not $port) {
            Write-Host "VERIFY: no CH340 port found (skipped)"
            exit 0
        }
        Write-Host "port = $port"
        $sp = New-Object System.IO.Ports.SerialPort($port, 115200, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
        $sp.ReadTimeout = 800
        try {
            $sp.Open()
            $sp.DiscardInBuffer()
            $buf = New-Object byte[] 8192
            $sb = New-Object System.Text.StringBuilder
            $total = 0
            $deadline = (Get-Date).AddSeconds($VerifySeconds)
            while ((Get-Date) -lt $deadline) {
                try {
                    $n = $sp.Read($buf, 0, $buf.Length)
                    if ($n -gt 0) { $total += $n; [void]$sb.Append([System.Text.Encoding]::ASCII.GetString($buf, 0, $n)) }
                } catch [System.TimeoutException] { }
            }
            Write-Host "UART_BYTES=$total"
            if ($total -gt 0) {
                Write-Output $sb.ToString()
                Write-Host "===== VERIFY OK ====="
            } else {
                Write-Host "VERIFY: no UART data (PL may not be running / TX wiring)"
            }
        } catch {
            Write-Host ("VERIFY FAIL: " + $_.Exception.Message)
        } finally {
            if ($sp -ne $null) { if ($sp.IsOpen) { $sp.Close() }; $sp.Dispose() }
        }
    }
    exit 0
} else {
    Write-Host "===== FLASH FAILED after $Retries attempts ====="
    Write-Host "Hints:"
    Write-Host "  1. Check that the board 12V power LED is on."
    Write-Host "  2. Swap the USB cable (power-only cables cause device flapping)."
    Write-Host "  3. Try another USB port (rear I/O, USB 2.0 preferred)."
    Write-Host "  4. If segments<8 keeps failing, physically replug the JTAG cable."
    exit 1
}
