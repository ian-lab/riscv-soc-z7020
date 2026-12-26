param(
    [string]$OutFile = "<WORKSPACE>\evidence\a3_uart_com5.log",
    [int]$Seconds = 240,
    [string]$PortName = "<COM_PORT>",
    [string]$StimulusByte = '',
    [int]$StimulusAfterMs = 15000,
    [string]$StimulusMarker = ''
)
$ErrorActionPreference = "Stop"
$ready = "$OutFile.ready"
$stop  = "$OutFile.stop"
Remove-Item $ready,$stop -ErrorAction SilentlyContinue
$sp = New-Object System.IO.Ports.SerialPort($PortName,115200,'None',8,'One')
$sp.ReadTimeout = 500
$sp.DtrEnable = $false
$sp.RtsEnable = $false
$sp.Open()
$sw = New-Object System.IO.StreamWriter($OutFile, $false, [System.Text.Encoding]::ASCII)
$sw.AutoFlush = $true
$sw.WriteLine("=== <COM_PORT> capture start $(Get-Date -Format o) 115200 8N1 ===")
Set-Content -Path $ready -Value "READY $(Get-Date -Format o)"
Write-Output "CAPTURE_READY $OutFile"
$deadline = (Get-Date).AddSeconds($Seconds)
$t0 = Get-Date
$stimulusSent = $false
Remove-Item ($OutFile + ".ts") -ErrorAction SilentlyContinue
try {
    while ((Get-Date) -lt $deadline) {
        if (Test-Path $stop) { Write-Output "STOP_FLAG"; break }
        try {
            $chunk = $sp.ReadExisting()
        } catch [System.TimeoutException] {
            $chunk = ""
        }
        if ($chunk -and $chunk.Length -gt 0) {
            $sw.Write($chunk)
            if (-not $stimulusSent -and $StimulusByte -and (($StimulusMarker -and $chunk.Contains($StimulusMarker)) -or (((Get-Date) - $t0).TotalMilliseconds -ge $StimulusAfterMs))) {
                $sp.Write($StimulusByte)
                $stimulusSent = $true
                Write-Output ('STIMULUS_SENT ' + $StimulusByte)
            }
            $ts = ((Get-Date) - $t0).TotalSeconds.ToString("F3")
            foreach ($ln in ($chunk -split "`r?`n")) {
                if ($ln -ne "") { Add-Content -Path ($OutFile + ".ts") -Value "[+$ts] $ln" -Encoding ascii }
            }
            Write-Output ("CHUNK " + ($chunk -replace "`r","\r" -replace "`n","\n"))
        } else {
            Start-Sleep -Milliseconds 50
        }
        if ($chunk -match "CRC final|CoreMark 1\.0|PORTABLE_FINI") {
            Start-Sleep -Seconds 2
            $rest = $sp.ReadExisting()
            if ($rest) { $sw.Write($rest); Write-Output ("TAIL " + ($rest -replace "`r","\r" -replace "`n","\n")) }
            Write-Output "COMPLETE_MARKER_SEEN"
            break
        }
    }
} finally {
    Start-Sleep -Milliseconds 200
    $rest = $sp.ReadExisting()
    if ($rest) { $sw.Write($rest) }
    $sw.WriteLine("=== <COM_PORT> capture end $(Get-Date -Format o) ===")
    $sw.Close(); $sp.Close()
    Write-Output "CAPTURE_DONE"
}
