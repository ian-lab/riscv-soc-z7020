param(
    [Parameter(Mandatory=$true)][string]$OutFile,
    [int]$Seconds = 60,
    [string]$Port = '<COM_PORT>',
    [int]$Baud = 115200
)

$sp = New-Object System.IO.Ports.SerialPort($Port, $Baud, 'None', 8, 'One')
$sp.ReadTimeout = 300
$sw = $null
try {
    $sp.Open()
    $sw = New-Object System.IO.StreamWriter($OutFile, $false)
    $sw.AutoFlush = $true
    $buf = New-Object byte[] 4096
    $deadline = (Get-Date).AddSeconds($Seconds)
    while ((Get-Date) -lt $deadline) {
        try {
            $n = $sp.Read($buf, 0, $buf.Length)
            if ($n -gt 0) {
                $sw.Write([System.Text.Encoding]::ASCII.GetString($buf, 0, $n))
            }
        } catch { }
    }
} catch {
    Set-Content -LiteralPath $OutFile -Value ("OPEN_FAIL: " + $_.Exception.Message)
    $sw = $null
} finally {
    if ($sw) {
        $sw.WriteLine("")
        $sw.WriteLine("=== CAPTURE_END ===")
        $sw.Close()
    }
    if ($sp.IsOpen) { $sp.Close() }
}
