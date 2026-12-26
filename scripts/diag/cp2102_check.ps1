# CP2102 (J17) 诊断：保存为 .ps1 或直接逐行在 PowerShell 跑
$bad = 'USB\VID_0000&PID_0002\8&1DC14B6F&0&14'

Write-Output "=== 1. 坏设备最后一次插入 ==="
$d = Get-PnpDeviceProperty -InstanceId $bad -KeyName DEVPKEY_Device_LastArrivalDate -ErrorAction SilentlyContinue
if ($d) { $d.Data } else { "无" }

Write-Output "=== 2. 当前 CP2102 (VID_10C4) ==="
$cp = Get-PnpDevice -PresentOnly -ErrorAction SilentlyContinue | Where-Object { $_.InstanceId -match 'VID_10C4' }
if ($cp) { $cp | Select-Object Status,FriendlyName,InstanceId | Format-Table -AutoSize } else { "不在位" }

Write-Output "=== 3. 当前 COM 口 ==="
Get-PnpDevice -Class Ports -PresentOnly -ErrorAction SilentlyContinue | Select-Object FriendlyName,InstanceId | Format-Table -AutoSize

Write-Output "=== 4. 建议动作 ==="
Write-Output "若第 2 项仍为空：换一根【能传数据】的 Micro-USB 线（很多线只能充电），"
Write-Output "确认插的是 J17（UART 口，通常标 UART/USB2UART），不是 J19（JTAG 口）。"
