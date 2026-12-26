# p9_board_accept.ps1 - P9 IRQ aggregator board acceptance.
# Requires a board-gated irq_demo_brd.hex carrier bit and physical <COM_PORT>.
# Each run: restart hw_server (freshness), start <COM_PORT> capture first, cold boot via xsdb,
# wait for T1..T5 output, optionally inject one T1 byte and optionally press GPIO key.
param(
    [int]$Runs = 2,
    [switch]$SkipHwServerRestart,
    [switch]$SkipT5Key,
    [string]$ExpectBitMd5 = 'PENDING',
    [int]$CaptureSeconds = 90
)
$ErrorActionPreference = 'Stop'
$WS = '<WORKSPACE>'
$XSD = '<VIVADO_ROOT>/bin/xsdb.bat'
$HWSRV = '<VIVADO_ROOT>/bin/hw_server.bat'
$BIT = Join-Path $WS 'p9_irq.bit'
$FSBL = Join-Path $WS 'a2_win_files/fsbl_v11.elf'
$CAP = Join-Path $WS 'scripts/com5_capture.ps1'
$EV = Join-Path $WS ('evidence/p9_irq_' + (Get-Date -Format yyyyMMdd_HHmmss))
$summary = @()
function Md5([string]$p) { $m=[Security.Cryptography.MD5]::Create(); try { return ([BitConverter]::ToString($m.ComputeHash([IO.File]::ReadAllBytes($p)))).Replace('-','') } finally { $m.Dispose() } }
function WaitReady([string]$p,[int]$sec=20) { for($i=0;$i -lt $sec*5;$i++){if(Test-Path -LiteralPath ($p+'.ready')){return $true};Start-Sleep -Milliseconds 200};return $false }
function GetLog([string]$p) { if(Test-Path -LiteralPath $p){return Get-Content -LiteralPath $p -Raw -ErrorAction SilentlyContinue}; return '' }
if (!(Test-Path -LiteralPath $BIT)) { throw 'BIT_MISSING' }
if (!(Test-Path -LiteralPath $FSBL)) { throw 'FSBL_MISSING' }
New-Item -ItemType Directory -Path $EV -Force | Out-Null
$md5 = Md5 $BIT; Write-Output ('BIT_MD5=' + $md5)
if (($ExpectBitMd5 -ne 'PENDING') -and ($md5 -ne $ExpectBitMd5.ToUpperInvariant())) { throw 'BIT_MD5_MISMATCH' }
if (-not $SkipHwServerRestart) {
    Write-Output 'HW_SERVER_FRESHNESS_RESTART'
    try { & taskkill /F /IM hw_server.exe 2>&1 | ForEach-Object { Write-Output $_ } } catch { Write-Output 'HW_SERVER_NOT_RUNNING_CONTINUE' }
    Start-Sleep -Seconds 2
    Start-Process -WindowStyle Hidden -FilePath $HWSRV
    $up=$false; for($i=0;$i -lt 150;$i++){try{$c=New-Object Net.Sockets.TcpClient('127.0.0.1',3121);$c.Close();$up=$true;break}catch{Start-Sleep -Milliseconds 200}}
    if(!$up){throw 'HW_SERVER_NOT_UP'}
}
for($r=1;$r -le $Runs;$r++) {
    $log=Join-Path $EV ('run'+$r+'_com5.log')
    Remove-Item -LiteralPath $log,($log+'.ready'),($log+'.stop'),($log+'.ts') -Force -ErrorAction SilentlyContinue
    $capProc=Start-Process -WindowStyle Hidden -FilePath 'powershell.exe' -ArgumentList @('-NoProfile','-ExecutionPolicy','Bypass','-File',$CAP,'-OutFile',$log,'-Seconds',$CaptureSeconds,'-PortName','<COM_PORT>','-StimulusByte','K','-StimulusAfterMs','15000','-StimulusMarker','IRQ_DEMO:MAGIC_OK') -PassThru
    if(!(WaitReady $log 20)){throw ('CAPTURE_NOT_READY_RUN'+$r)}
    Write-Output ('RUN'+$r+'_CAPTURE_READY')
    & $XSD (Join-Path $WS 'verify/a3_cold_boot.tcl') $BIT $FSBL 3121 2>&1 | Tee-Object -FilePath (Join-Path $EV ('run'+$r+'_coldboot.txt')) | Out-Null
    Start-Sleep -Milliseconds 100
    # T1 stimulus is emitted by the already-open capture process (<COM_PORT> is exclusive).
    $deadline=(Get-Date).AddSeconds($CaptureSeconds)
    do {
        Start-Sleep -Milliseconds 500
        $u=GetLog $log
        if($u.Contains('IRQ_DEMO:PASS_ALL') -or $u.Contains('IRQ_DEMO:FAIL') -or ((Get-Date)-gt $deadline)){break}
    } while($true)
    $u=GetLog $log
    $u | Out-File -LiteralPath (Join-Path $EV ('run'+$r+'_summary.txt')) -Encoding ascii
    $pass=($u.Contains('IRQ_DEMO:PASS_ALL') -and $u.Contains('T1 F') -and $u.Contains('T2a F') -and $u.Contains('T3a F') -and $u.Contains('T3b F') -and $u.Contains('T4 F'))
    $t5=($u.Contains('T5 F') -or $u.Contains('T5 SKIP nokey'))
    if(!$t5){$pass=$false}
    $line='RUN'+$r+' PASS='+$pass+' T5='+$t5
    $summary += $line; Write-Output $line
    New-Item -ItemType File -Path ($log+'.stop') -Force | Out-Null
    if(!$capProc.HasExited){$capProc.WaitForExit(5000)|Out-Null}
}
$summary | Out-File -LiteralPath (Join-Path $EV 'summary.txt') -Encoding ascii
$all=($summary.Count -eq $Runs -and -not ($summary -match 'PASS=False'))
if($all){Write-Output 'P9_BOARD_ACCEPT_RESULT=PASS_ALL_RUNS';exit 0}else{Write-Output 'P9_BOARD_ACCEPT_RESULT=FAIL';exit 1}
