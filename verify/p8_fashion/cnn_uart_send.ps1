# cnn_uart_send.ps1 - P7 UART CNN link tool (echo bring-up / built-in self-test / image send)
# Frame layout (matches sw/apps/cnn_uart_recog.c and cnn_uart_ui/index.html):
#   EB 90 | CMD | STATUS | LEN_LO LEN_HI(u16 LE) | PAYLOAD | CKS
#   CKS = additive sum mod 256 of all bytes after the two magic bytes.
# Stop-and-wait protocol: one frame per response. This file stays pure ASCII (PS 5.1 reads .ps1 as ANSI).
# Usage:
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\cnn_uart_send.ps1 -Mode echo
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\cnn_uart_send.ps1 -Mode selftest
#   powershell.exe -NoProfile -ExecutionPolicy Bypass -File scripts\cnn_uart_send.ps1 -Mode image -Path digit.pgm
param(
    [ValidateSet('echo', 'selftest', 'image')]
    [string]$Mode = 'echo',
    [string]$Path = '',
    [string]$PortName = '<COM_PORT>',
[int]$Baud = 115200,
[int]$TimeoutMs = 8000,
[string]$ExpectLabels = '7,2,1,0,4,1,4,9,5,9'
)

$ErrorActionPreference = 'Stop'
$M0 = 0xEB
$M1 = 0x90
# Expected labels default to built-in MNIST vectors (sw/apps/cnn_test.h).
# Override with -ExpectLabels for other models (fashion: 9,2,1,1,1,4,6,5,7,4).
# PS 5.1 -File mode passes every argument as a plain string, so a comma list
# cannot bind to [int[]]; parse it here instead.
$labelArr = @($ExpectLabels.Split(',') | ForEach-Object { [int]$_.Trim() })
if ($labelArr.Count -ne 10) { throw ('ExpectLabels needs 10 entries, got ' + $labelArr.Count) }

function Build-Frame([int]$cmd, [int]$status, [byte[]]$payload) {
    $len = 0
    if ($null -ne $payload) { $len = $payload.Length }
    $buf = New-Object byte[] (7 + $len)
    $buf[0] = $M0
    $buf[1] = $M1
    $buf[2] = [byte]$cmd
    $buf[3] = [byte]$status
    $buf[4] = [byte]($len -band 0xFF)
    $buf[5] = [byte](($len -shr 8) -band 0xFF)
    $cks = ($cmd + $status + [int]$buf[4] + [int]$buf[5]) -band 0xFF
    for ($i = 0; $i -lt $len; $i++) {
        $buf[6 + $i] = $payload[$i]
        $cks = ($cks + [int]$payload[$i]) -band 0xFF
    }
    $buf[6 + $len] = [byte]$cks
    return ,$buf
}

function Read-Frame([System.IO.Ports.SerialPort]$sp, [int]$timeoutMs) {
    # Scan for magic and parse one frame; skips non-frame garbage (banner text etc.); $null on timeout
    $acc = New-Object 'System.Collections.Generic.List[byte]'
    $sw = [System.Diagnostics.Stopwatch]::StartNew()
    $tmp = New-Object byte[] 4096
    while ($sw.ElapsedMilliseconds -lt $timeoutMs) {
        if ($sp.BytesToRead -gt 0) {
            $n = $sp.BaseStream.Read($tmp, 0, [Math]::Min($tmp.Length, $sp.BytesToRead))
            for ($i = 0; $i -lt $n; $i++) { $acc.Add($tmp[$i]) }
        } else {
            Start-Sleep -Milliseconds 2
        }
        $s = -1
        for ($i = 0; $i -lt $acc.Count - 1; $i++) {
            if (($acc[$i] -eq $M0) -and ($acc[$i + 1] -eq $M1)) { $s = $i; break }
        }
        if ($s -ge 0) {
            if ($s -gt 0) { $acc.RemoveRange(0, $s) }
            if ($acc.Count -ge 6) {
                $len = [int]$acc[4] + [int]$acc[5] * 256
                $total = 6 + $len + 1
                if ($acc.Count -ge $total) {
                    $cks = 0
                    for ($i = 2; $i -lt 6 + $len; $i++) { $cks = ($cks + [int]$acc[$i]) -band 0xFF }
                    if ([int]$acc[$total - 1] -eq $cks) {
                        $pl = New-Object byte[] $len
                        for ($i = 0; $i -lt $len; $i++) { $pl[$i] = $acc[6 + $i] }
                        return @{ cmd = [int]$acc[2]; status = [int]$acc[3]; payload = $pl }
                    }
                    Write-Output ('WARN checksum mismatch at magic offset, resync')
                    $acc.RemoveRange(0, 2)
                }
            }
        } elseif ($acc.Count -gt 1) {
            $acc.RemoveRange(0, $acc.Count - 1)
        }
    }
    return $null
}

function Check-Resp($r, [string]$ctx) {
    if ($null -eq $r) {
        Write-Output ($ctx + '_FAIL timeout waiting response')
        exit 1
    }
    if ($r.cmd -eq 0x4E) {
        Write-Output ($ctx + '_FAIL board NAK code=' + $r.status)
        exit 1
    }
}

function Read-Pgm28([string]$path) {
    $b = [System.IO.File]::ReadAllBytes($path)
    if ($b.Length -lt 15) { throw 'PGM file too small' }
    if (-not (($b[0] -eq 80) -and ($b[1] -eq 53))) { throw 'only P5 PGM supported' }
    $pos = 2
    $vals = @()
    while ($vals.Count -lt 3) {
        while ($true) {
            while (($pos -lt $b.Length) -and ($b[$pos] -le 32)) { $pos++ }
            if (($pos -lt $b.Length) -and ($b[$pos] -eq 35)) {
                while (($pos -lt $b.Length) -and ($b[$pos] -ne 10)) { $pos++ }
                continue
            }
            break
        }
        $st = $pos
        while (($pos -lt $b.Length) -and ($b[$pos] -gt 32)) { $pos++ }
        if ($st -eq $pos) { throw 'PGM header truncated' }
        $vals += [int][System.Text.Encoding]::ASCII.GetString($b, $st, $pos - $st)
    }
    if (($vals[0] -ne 28) -or ($vals[1] -ne 28) -or ($vals[2] -ne 255)) {
        throw ('unsupported PGM geometry/maxval: ' + ($vals -join ' '))
    }
    $pos++
    if (($b.Length - $pos) -ne 784) {
        while (($pos -lt $b.Length) -and ($b[$pos] -le 32)) { $pos++ }
    }
    if (($b.Length - $pos) -ne 784) { throw ('pixel data length ' + ($b.Length - $pos) + ' != 784') }
    $px = New-Object byte[] 784
    [Array]::Copy($b, $pos, $px, 0, 784)
    return ,$px
}

$sp = New-Object System.IO.Ports.SerialPort($PortName, $Baud, 'None', 8, 'One')
$sp.DtrEnable = $false
$sp.RtsEnable = $false
$sp.ReadTimeout = $TimeoutMs
try {
    $sp.Open()
} catch {
    Write-Output ('PORT_OPEN_FAIL ' + $PortName + ': ' + $_.Exception.Message)
    exit 1
}
Write-Output ('PORT_OPEN ' + $PortName + ' @' + $Baud)
try {
    Start-Sleep -Milliseconds 200
    # Drain banner / leftover bytes (board prints its startup banner once)
    $drain = New-Object byte[] 4096
    while ($sp.BytesToRead -gt 0) {
        $nn = $sp.BaseStream.Read($drain, 0, $drain.Length)
        if ($nn -le 0) { break }
    }

    if ($Mode -eq 'echo') {
        $msg = [System.Text.Encoding]::ASCII.GetBytes('HELLO_P7')
        $f = Build-Frame 0x45 0 $msg
        $sp.Write($f, 0, $f.Length)
        $r = Read-Frame $sp $TimeoutMs
        Check-Resp $r 'ECHO'
        $txt = [System.Text.Encoding]::ASCII.GetString($r.payload)
        if (($r.cmd -eq 0x45) -and ($txt -eq 'HELLO_P7')) {
            Write-Output ('ECHO_PASS payload=' + $txt)
        } else {
            Write-Output ('ECHO_FAIL cmd=0x' + ('{0:X2}' -f $r.cmd) + ' payload=' + $txt)
            exit 1
        }
    }
    elseif ($Mode -eq 'selftest') {
        $pass = 0
        for ($idx = 0; $idx -lt 10; $idx++) {
            $f = Build-Frame 0x54 0 ([byte[]]@($idx))
            $sp.Write($f, 0, $f.Length)
            $r = Read-Frame $sp $TimeoutMs
            if ($null -eq $r) { Write-Output ('T' + $idx + ': TIMEOUT'); continue }
            if ($r.cmd -eq 0x4E) { Write-Output ('T' + $idx + ': NAK code=' + $r.status); continue }
            if ($r.status -ne 0) { Write-Output ('T' + $idx + ': STATUS=' + $r.status); continue }
            $argmax = [int]$r.payload[0]
            $cyc = [int]$r.payload[1] + [int]$r.payload[2] * 256 + [int]$r.payload[3] * 65536 + [int]$r.payload[4] * 16777216
            $ok = ($argmax -eq $labelArr[$idx])
            if ($ok) { $pass++ }
            $tag = 'WRONG'
            if ($ok) { $tag = 'OK' }
            Write-Output ('T' + $idx + ': pred=' + $argmax + ' expect=' + $labelArr[$idx] + ' ' + $tag + ' cyc=' + $cyc)
        }
        Write-Output ('SELFTEST_SUMMARY ' + $pass + '/10')
        if ($pass -eq 10) { Write-Output 'SELFTEST_PASS' }
        else { Write-Output 'SELFTEST_FAIL'; exit 1 }
    }
    elseif ($Mode -eq 'image') {
        if (-not $Path) {
            Write-Output 'IMAGE_FAIL: -Path required (.pgm P5 28x28 maxval255, or .raw exactly 784 bytes)'
            exit 1
        }
        $px = $null
        try {
            if ($Path.ToLower().EndsWith('.pgm')) { $px = Read-Pgm28 $Path }
            else {
                $px = [System.IO.File]::ReadAllBytes($Path)
                if ($px.Length -ne 784) { throw ('raw file must be exactly 784 bytes, got ' + $px.Length) }
            }
        } catch {
            Write-Output ('IMAGE_FAIL load: ' + $_.Exception.Message)
            exit 1
        }
        $f = Build-Frame 0x49 0 $px
        $sp.Write($f, 0, $f.Length)
        $r = Read-Frame $sp $TimeoutMs
        Check-Resp $r 'IMAGE'
        if ($r.status -ne 0) { Write-Output ('IMAGE_FAIL engine STATUS=' + $r.status); exit 1 }
        $argmax = [int]$r.payload[0]
        $cyc = [int]$r.payload[1] + [int]$r.payload[2] * 256 + [int]$r.payload[3] * 65536 + [int]$r.payload[4] * 16777216
        $logits = @()
        for ($i = 0; $i -lt 10; $i++) {
            $o = 5 + 4 * $i
            $v = [int]$r.payload[$o] + [int]$r.payload[$o + 1] * 256 + [int]$r.payload[$o + 2] * 65536 + [int]$r.payload[$o + 3] * 16777216
            if ($v -ge 2147483648) { $v -= 4294967296 }
            $logits += $v
        }
        Write-Output ('IMAGE_RESULT pred=' + $argmax + ' cyc=' + $cyc + ' logits=' + ($logits -join ','))
    }
} finally {
    $sp.Close()
}
