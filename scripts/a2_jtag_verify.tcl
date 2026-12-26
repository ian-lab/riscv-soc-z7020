#=============================================================================
# a2_jtag_verify.tcl - A2 PL 侧数据通路验证（JTAG console 版，任务 #41）
#
# 背景：K7/E17 复位键会清 PL 配置，不能靠按键启动 SoC；PS 经 JTAG 读 PL 窗口
#   受 level shifter 限制。故改用 BSCANE2(USER1) JTAG 调试通道观察 SoC 打印。
#   SoC 复位释放后自动从 BRAM 0 执行 ddr_path_test v2，经 0xF000_0010 把字符
#   写入 rv_jtag_dbg，host 用 jtag_console.tcl 的 irshift/drshift 序列读取。
#
# 流程：
#   1. 烧写比特流（含 PS7 + a2_top + ddr_path_test v2 预载 BRAM）
#   2. FSBL 校准 DDR：选 core0 -> rst -cores -> dow fsbl -> con -> 等 g_phase==3
#   3. xsdb 预填 DDR 图案（PL 侧 ddr_path_test 期望值）
#   4. 调用 jtag_console.tcl 读取 SoC 打印，判定 PASS/FAIL
#
# 用法：xsdb a2_jtag_verify.tcl <bitfile> <fsbl_elf> [secs]
#=============================================================================
set bit   [lindex $argv 0]
set fsbl  [lindex $argv 1]
set secs  [lindex $argv 2]
set port  [lindex $argv 3]
if {$secs eq ""} { set secs 20 }
if {$port eq ""} { set port 3212 }

puts "=== A2 JTAG VERIFY ==="
puts "BIT:  $bit"
puts "FSBL: $fsbl"
puts "SECS: $secs"
puts "PORT: $port"

# 必须显式连到 shell 层启动的 hw_server 端口（3212）。
# 裸 connect 会让 xsdb 自行拉起默认实例（3121），那边没有电缆，
# 目标枚举为空 -> "no targets found" -> fpga -f 失败。
if {[catch {connect -host 127.0.0.1 -port $port} e]} {
    puts "CONNECT_FAIL: $e"
    exit 1
}

# 枚举目标重试（hw_server 刚起来时可能还没发现电缆）
set tlist {}
for {set i 0} {$i < 20} {incr i} {
    catch {set tlist [targets]}
    if {[llength $tlist] > 0} { break }
    after 300
}

#--------------------------------------------------------------------------
# 1. 烧写比特流
#--------------------------------------------------------------------------
if {![file exists $bit]} { puts "BITFILE_NOT_FOUND: $bit"; exit 1 }
set ok 0
foreach filt {{name =~ "*APU*"} {name =~ "*xc7z020*"}} {
    if {[catch {targets -set -nocase -filter $filt} e]} {
        puts "  select fail: $e"
        continue
    }
    if {[catch {fpga -f $bit} err]} {
        puts "  fpga -f fail: $err"
        continue
    }
    set ok 1
    break
}
if {!$ok} { puts "VERIFY_RESULT: FAIL (fpga -f)"; exit 1 }
puts "BIT_OK"

#--------------------------------------------------------------------------
# 2. FSBL 校准 DDR：core0 + rst -cores + dow + con
#--------------------------------------------------------------------------
if {[catch {targets -set -nocase -filter {name =~ "*Cortex-A9*#0*"}} e]} {
    puts "CORE0_SELECT_FAIL: $e"
    puts "VERIFY_RESULT: FAIL (core0 select)"
    exit 1
}
if {[catch {rst -cores} e]} { puts "rst_cores_fail: $e" }
if {[catch {dow $fsbl} e]} {
    puts "DOW_FAIL: $e"
    puts "VERIFY_RESULT: FAIL (dow fsbl)"
    exit 1
}
puts "FSBL_DOWNLOADED"
con

# 轮询 g_phase==3（先 stop halt 再 mrd）
set fsbl_done 0
for {set i 0} {$i < 30} {incr i} {
    after 1000
    catch {stop}
    if {[catch {set ph [mrd 0x2100 1]} e]} { continue }
    if {[string first "00000003" $ph] >= 0} { set fsbl_done 1; break }
}
catch {stop}

if {!$fsbl_done} {
    puts "VERIFY_RESULT: FAIL (fsbl phase timeout, last=[mrd 0x2100 1])"
    exit 1
}
puts "G_PHASE: [mrd 0x2100 1]"
puts "G_RESULT: [mrd 0x5a4 1]"
puts "G_ERRS: [mrd 0x5a8 1]"

set gres  [mrd 0x5a4 1]
set gerrs [mrd 0x5a8 1]
if {[string first "00000000" $gres] < 0 || [string first "00000000" $gerrs] < 0} {
    puts "VERIFY_RESULT: FAIL (ps_ddr: g_result=$gres g_errs=$gerrs)"
    exit 1
}
puts "PS_DDR_OK"

#--------------------------------------------------------------------------
# 2.5 使能 level shifter（PS 访问 PL AXI 窗口的门禁）
#     实测教训：FSBL 只做 ps7_init（DDR 校准），不含 level shifter 使能。
#     PS 直接 mwr 0x4000_0010（DBG_TX 所在窗口）会被拦截：
#       "Blocked address ... Level shifters are not enabled"
#     Zynq TRM：SLCR_LEVEL_SHIFTER = 0xF800_0004
#       bit0 = A9 MPU level shifter enable, bit1 = DMA level shifter enable
#     写前需解锁 SLCR（0xF800_0008 <= 0xDF0D）。
#     注意：xsdb 无 psu_init 命令（那是 Vitis 的），故直接 mwr。
#--------------------------------------------------------------------------
if {[catch {targets -set -nocase -filter {name =~ "*APU*"}} e]} {
    puts "SELECT_APU_FAIL: $e"; exit 1
}
mwr -force 0xF8000008 0x0000DF0D
mwr -force 0xF8000004 0x00000003
mwr -force 0xF8000008 0x00000000
puts "LEVEL_SHIFTERS_ENABLED"

#--------------------------------------------------------------------------
# 3. xsdb 预填 DDR 图案（PL 侧 ddr_path_test 期望值）
#    PL 窗口 0x4000_0000 -> DDR 物理 0x1000_0000
#--------------------------------------------------------------------------
mwr 0x10000000 0xA5A5A5A5
mwr 0x10000010 0x5A5A5A5A
puts "DDR_PREFILL_DONE"
puts "DDR_CHECK_0: [mrd 0x10000000 1]"
puts "DDR_CHECK_1: [mrd 0x10000010 1]"

#--------------------------------------------------------------------------
# 4. JTAG console 读取 SoC 打印
#    SoC 复位释放后自动从 BRAM 0 执行，无需按键。
#    这里直接 source jtag_console.tcl（不传 bit，避免重复烧写）。
#--------------------------------------------------------------------------
set root $HOME/projects/riscv-soc-z7020
# Tcl 的 source 会把参数追加到全局 argv，而 jtag_console.tcl 开头就读 argv。
# 外层 argv 仍残留 {bit fsbl secs port}，若不清空，内层会把 fsbl 路径当比特流
# 重烧后退出。故先置空 argv，再传 {secs port}：内层用 secs 设扫描秒数，
# bit 为空跳过烧写；port 供内层显式连接本会话的 hw_server（3212），
# 否则内层裸 connect 会另起默认实例（3121，无电缆）-> target list is empty。
set argv [list $secs $port]
source $root/fpga/tcl/jtag_console.tcl

exit 0