# 打印 jtag sequence 全部帮助，并尝试用 drshift 读 IDCODE 验证语法
set rc [catch {help {jtag sequence}} out]
# 帮助很长，逐段打印末尾部分（run 等子命令）
set lines [split $out "\n"]
set n [llength $lines]
for {set i 0} {$i < $n} {incr i} {
    set l [lindex $lines $i]
    if {[string match "*sequence run*" $l] || [string match "*sequence state*" $l]} {
        set s $i
        if {$s > 0} { incr s -1 }
        set e [expr {$s + 18}]
        puts "----"
        for {set k $s} {$k <= $e && $k < $n} {incr k} { puts [lindex $lines $k] }
    }
}
exit 0
