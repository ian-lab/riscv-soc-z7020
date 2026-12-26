#=============================================================================
# jtag_console.tcl - 经 BSCANE2(USER1) 读取 CPU 的 printf 输出
#
#   xsdb jtag_console.tcl <秒数> [比特流]
#
# 被 a2_jtag_verify.tcl source 调用时，argv 为 {secs port}：第 2 个元素是
# hw_server 端口而非比特流。用「是否为已存在文件」区分两者，避免把端口号
# 当比特流路径（曾实测 BITFILE_NOT_FOUND: 3212）。
#
# 无握手设计：host 在 TDI 里带地址，FPGA 在 capture 时回该地址的字节 + WPTR。
# 地址有 1 轮流水，所以送 addr+1 取回 addr 的数据。
# 每个字节读两次，不一致再读第三次取多数，抑制跨时钟域偶发误采样。
#
# DR 布局：[31] valid  [30:20] wptr  [19:12] data
#=============================================================================
set secs 15
if {[llength $argv] > 0} { set secs [lindex $argv 0] }
set bit ""
set port ""
foreach a $argv {
    if {$a eq ""} continue
    if {[file exists $a]} {
        # 已存在的文件路径 -> 比特流（可选烧写）
        set bit $a
    } elseif {[string is integer -strict $a] && [llength $argv] > 1} {
        # 纯整数且还有其它参数 -> hw_server 端口
        set port $a
    }
}

if {$port ne ""} {
    connect -host 127.0.0.1 -port $port
} else {
    connect
}

# XSCT 需要先枚举一次目标，才会真正打开 JTAG 链；hw_server 刚起来时可能还没
# 发现电缆，这里重试几次直到枚举出目标
set tlist {}
for {set i 0} {$i < 20} {incr i} {
    catch {set tlist [targets]}
    if {[llength $tlist] > 0} { break }
    after 300
}
catch {jtag targets} jlist

#--------------------------------------------------------------------------
# 可选：先烧写（PL 重新配置后程序从头跑）
#--------------------------------------------------------------------------
if {$bit ne ""} {
    if {![file exists $bit]} { puts "BITFILE_NOT_FOUND: $bit"; exit 1 }
    if {[catch {targets -nocase -set -filter {name =~ "*APU*"}} e]} {
        puts "SELECT_APU_FAIL: $e"; exit 1
    }
    if {[catch {fpga -f $bit} e2]} {
        puts "PROGRAM_FAIL: $e2"; exit 1
    }
    puts "PROGRAMMED: $bit"
}

if {[catch {jtag targets -set -nocase -filter {name =~ "*xc7z020*"}} e]} {
    puts "SELECT_JTAG_FAIL: $e"; exit 1
}

set g_scans 0

proc read_at {addr} {
    global g_scans
    set s [jtag sequence]
    $s state IDLE
    $s irshift -state IDLE -integer 6 0x02
    $s drshift -capture -state IDLE -integer 32 [expr {$addr & 0x3FF}]
    set v [$s run -integer]
    incr g_scans
    if {$v < 0} { set v [expr {$v + 0x100000000}] }
    return $v
}

proc read_data {addr} {
    return [expr {([read_at [expr {$addr + 1}]] >> 12) & 0xFF}]
}

# 读一个字节：两次一致即采信，否则第三次取多数
proc read_byte {addr} {
    set a [read_data $addr]
    set b [read_data $addr]
    if {$a == $b} { return $a }
    set c [read_data $addr]
    if {$c == $a} { return $c }
    return $b
}

#--------------------------------------------------------------------------
# 主循环
#--------------------------------------------------------------------------
set SCAN_MAX 1024
set t0    [clock milliseconds]
set stop  [expr {$t0 + $secs * 1000}]
set bytes 0
set wptr  0
set printed    0
set wptr_last  -1
set last_growth [clock milliseconds]

while {[clock milliseconds] < $stop} {
    set v [read_at 0]
    set wptr [expr {($v >> 20) & 0x7FF}]

    if {$wptr != $wptr_last} {
        set wptr_last $wptr
        set last_growth [clock milliseconds]
    }

    while {$printed < $wptr && $printed < $SCAN_MAX} {
        set data [read_byte $printed]
        if {$data == 10} {
            puts ""
        } elseif {$data != 13} {
            puts -nonewline [format %c $data]
        }
        flush stdout
        incr printed
        incr bytes
        set last_growth [clock milliseconds]
    }

    if {$printed >= $SCAN_MAX} { break }

    # 有输出且持续 2 秒没有新增，认为程序已经打完
    if {$printed > 0 && ([clock milliseconds] - $last_growth) > 2000} { break }
}

puts ""
puts "READ_BYTES: $bytes"
puts "SCANS: $g_scans"
puts "WPTR: $wptr"
set el [expr {[clock milliseconds] - $t0}]
if {$el > 0} { puts "SCAN_PER_SEC: [expr {$g_scans * 1000 / $el}]" }
exit 0
