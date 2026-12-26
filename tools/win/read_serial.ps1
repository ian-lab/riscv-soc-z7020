#=============================================================================
# read_serial.ps1 - Read the PL UART (CH340 USB-TTL) on the Windows side
#
# Auto-detects the CH340 COM port, so it survives reboot renumbering.
#
# Usage:
#   powershell -ExecutionPolicy Bypass -File read_serial.ps1
#   powershell -ExecutionPolicy Bypass -File read_serial.ps1 -Seconds 10
#   powershell -ExecutionPolicy Bypass -File read_serial.ps1 -PortName <COM_PORT>
#
# Expected output after flashing uart_test.bit:
#   HB 15  mtime=752306123  led=1
#   HB 16  mtime=802432845  led=0
#
# Health check: mtime increases by about 5.01e7 per line (50 MHz clock).
#=============================================================================
param(
    [string]$PortName = "",
    [int]$Seconds = 6,
    [int]$Baud = 115200
)

$ErrorActionPreference = "Continue"

function Find-Ch340Port {
    # FriendlyName looks like: USB-SERIAL CH340 (<COM_PORT>)
    $devs = Get-PnpDevice -PresentOnly -Class Ports -ErrorAction SilentlyContinue |
            Where-Object { $_.InstanceId -match 'VID_1A86&PID_7523' -and $_.Status -eq 'OK' }
    foreach ($d in $devs) {
        if ($d.FriendlyName -match '\((COM\d+)\)') { return $matches[1] }
    }
    return $null
}

if ($PortName -eq "") {
    $PortName = Find-Ch340Port
    if (-not $PortName) {
        Write-Host "ERROR: no CH340 serial port found."
        Write-Host "  Available ports: $([System.IO.Ports.SerialPort]::GetPortNames() -join ', ')"
        Write-Host "  Check the USB-TTL adapter is plugged in and not disabled."
        exit 1
    }
    Write-Host "auto-detected port: $PortName"
}

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, [System.IO.Ports.Parity]::None, 8, [System.IO.Ports.StopBits]::One)
$sp.ReadTimeout = 800

try {
    $sp.Open()
    $sp.DiscardInBuffer()
    $buf = New-Object byte[] 8192
    $sb = New-Object System.Text.StringBuilder
    $total = 0

    Write-Host "reading $Seconds s at $Baud 8N1 ..."
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $n = $sp.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $total += $n
                [void]$sb.Append([System.Text.Encoding]::ASCII.GetString($buf, 0, $n))
            }
        } catch [System.TimeoutException] { }
    }

    Write-Host ""
    Write-Host "TOTAL_BYTES=$total"
    Write-Host "-----BEGIN UART-----"
    Write-Output $sb.ToString()
    Write-Host "-----END UART-----"

    if ($total -eq 0) {
        Write-Host ""
        Write-Host "No data received. Possible causes:"
        Write-Host "  1. PL not configured (bitstream lost after power cycle) -> re-run flash_board.ps1"
        Write-Host "  2. Board 12V power off"
        Write-Host "  3. TX/RX wired wrong: FPGA uart_tx=R19(JM1-9) -> USB-TTL RXD"
        exit 2
    }
} catch {
    Write-Host ("ERROR opening {0}: {1}" -f $PortName, $_.Exception.Message)
    exit 1
} finally {
    if ($sp -ne $null) {
        if ($sp.IsOpen) { $sp.Close() }
        $sp.Dispose()
    }
}
