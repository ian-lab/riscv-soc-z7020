# 探测 Vivado 2018.3 批处理里可用的硬件命令
puts "=== 含 hw 的命令 ==="
puts [lsort [info commands *hw*]]
puts "=== 含 jtag/cable 的命令 ==="
puts [lsort [info commands *jtag*]]
puts [lsort [info commands *cable*]]
puts "=== 版本 ==="
puts [version -short]
