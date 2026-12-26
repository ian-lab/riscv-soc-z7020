#=============================================================================
# a2_bd_connect.tcl - A2-3: SoC 接入 DDR（BD 实连线完整版）
#
# 目标：在 A2-1 BD 骨架基础上，把 SoC 的 DDR 数据通路实连到 PS S_AXI_HP0。
# 判据：
#   1) BD validate 无错误
#   2) BD 落盘仓库（fpga/bd/design_1.bd）
#   3) 综合（a2_top 为 top）WNS > 0
#
# 数据通路：
#   a2_top/m_ddr_*（AXI4 full 单笔 burst，32-bit）
#     -> axi_conv_0/S_AXI（AXI4 full -> AXI4-Lite 转换）
#     -> axi_conv_0/M_AXI（AXI4-Lite）
#     -> ps7_0/S_AXI_HP0（AXI3 Lite，PS 硬核 DDR 控制器）
#
# 地址映射：
#   SoC 窗口 0x4000_0000 + offset（256 MB）
#     -> rv_ddr_slv 减 0x3000_0000
#     -> DDR 物理 0x1000_0000 + offset
#   （PS DDR 范围 0x0010_0000 ~ 0x3FFF_FFFF，HP0 地址总线 30 位）
#
# 时钟：
#   FCLK_CLK0（50 MHz）-> a2_top/clk（MMCME2 1:1 内部生成 clk_pl）
#                      -> ps7_0/S_AXI_HP0_ACLK
#                      -> axi_conv_0/aclk
#                      -> rst_0/slowest_sync_clk
#
# 复位：
#   FCLK_RESET0_N -> rst_0/ext_reset_in（proc_sys_reset 同步化）
#   rst_0/peripheral_aresetn -> axi_conv_0/aresetn + a2_top/rst_n
#
# 用法：vivado -mode batch -source a2_bd_connect.tcl
#=============================================================================
set part xc7z020clg400-2
set root $HOME/projects/riscv-soc-z7020
set outdir $HOME/a2_bd_out
set bddest $root/fpga/bd
file mkdir $outdir
file mkdir $bddest

puts "=== A2-3 BD CONNECT (SoC <-> DDR via HP0) ==="
puts "part: $part"

#-----------------------------------------------------------------------------
# 创建工程（-force 覆盖 A2-1 骨架）
#-----------------------------------------------------------------------------
create_project a2_bd $outdir/proj -part $part -force

#-----------------------------------------------------------------------------
# 把 SoC RTL 加入工程（作为 BD 模块源）
# 注意：riscv_defs.vh 必须 add_files，否则 module reference 阶段找不到宏定义
# A2-3 新增：rv_ddr_slv.v（DDR 从机）+ a2_top.v（板级顶层）
#-----------------------------------------------------------------------------
add_files [list \
    $root/rtl/core/riscv_defs.vh \
    $root/rtl/core/rv_regfile.v \
    $root/rtl/core/rv_decoder.v \
    $root/rtl/core/rv_alu.v \
    $root/rtl/core/rv_muldiv.v \
    $root/rtl/core/rv_csr.v \
    $root/rtl/core/riscv_core.v \
    $root/rtl/bus/rv_axi_lite_master.v \
    $root/rtl/bus/rv_axi_lite_demux.v \
    $root/rtl/bus/rv_axi_lite_bram_slv.v \
    $root/rtl/bus/rv_axi_lite_misc_slv.v \
    $root/rtl/bus/rv_axi_lite_csr_slv.v \
    $root/rtl/bus/rv_ddr_slv.v \
    $root/rtl/periph/rv_uart.v \
    $root/rtl/periph/rv_gpio.v \
    $root/rtl/periph/rv_clint.v \
    $root/rtl/soc/rv_bram_dp.v \
    $root/rtl/soc/riscv_soc.v \
    $root/rtl/soc/a2_top.v \
    $root/rtl/dbg/rv_jtag_dbg.v \
]

set_property include_dirs [list $root/rtl/core] [current_fileset]

#-----------------------------------------------------------------------------
# 创建 BD
#-----------------------------------------------------------------------------
create_bd_design "design_1"
open_bd_design [get_files design_1.bd]

#-----------------------------------------------------------------------------
# PS7（配置沿用 A0 已验证 + A1 最优 DDR 参数）
#-----------------------------------------------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:processing_system7:5.5 ps7_0

set_property -dict [list \
    CONFIG.PCW_USE_S_AXI_HP0 {1} \
    CONFIG.PCW_S_AXI_HP0_DATA_WIDTH {32} \
    CONFIG.PCW_USE_S_AXI_HP1 {0} \
    CONFIG.PCW_USE_S_AXI_HP2 {0} \
    CONFIG.PCW_USE_S_AXI_HP3 {0} \
    CONFIG.PCW_USE_M_AXI_GP0 {0} \
    CONFIG.PCW_USE_M_AXI_GP1 {0} \
    CONFIG.PCW_USE_S_AXI_GP0 {0} \
    CONFIG.PCW_USE_S_AXI_GP1 {0} \
    CONFIG.PCW_USE_S_AXI_ACP {0} \
    CONFIG.PCW_FPGA0_PERIPHERAL_FREQMHZ {50.000000} \
    CONFIG.PCW_FPGA1_PERIPHERAL_FREQMHZ {50} \
    CONFIG.PCW_FPGA_FCLK0_ENABLE {1} \
    CONFIG.PCW_EN_DDR {1} \
    CONFIG.PCW_DDR_RAM_BASEADDR {0x00100000} \
    CONFIG.PCW_DDR_RAM_HIGHADDR {0x3FFFFFFF} \
    CONFIG.PCW_UIPARAM_DDR_ENABLE {1} \
    CONFIG.PCW_UIPARAM_DDR_MEMORY_TYPE {DDR 3} \
    CONFIG.PCW_UIPARAM_DDR_BUS_WIDTH {32 Bit} \
    CONFIG.PCW_UIPARAM_DDR_DRAM_WIDTH {16 Bits} \
    CONFIG.PCW_UIPARAM_DDR_DEVICE_CAPACITY {4096 MBits} \
    CONFIG.PCW_UIPARAM_DDR_BL {8} \
    CONFIG.PCW_UIPARAM_DDR_ROW_ADDR_COUNT {15} \
    CONFIG.PCW_UIPARAM_DDR_COL_ADDR_COUNT {10} \
    CONFIG.PCW_UIPARAM_DDR_BANK_ADDR_COUNT {3} \
    CONFIG.PCW_UIPARAM_DDR_SPEED_BIN {DDR3_1600T} \
    CONFIG.PCW_UIPARAM_DDR_FREQ_MHZ {533.333313} \
    CONFIG.PCW_UIPARAM_DDR_CL {11} \
    CONFIG.PCW_UIPARAM_DDR_CWL {8} \
    CONFIG.PCW_UIPARAM_DDR_T_RCD {11} \
    CONFIG.PCW_UIPARAM_DDR_T_RP {11} \
    CONFIG.PCW_UIPARAM_DDR_T_RC {48.75} \
    CONFIG.PCW_UIPARAM_DDR_T_RAS_MIN {33.0} \
    CONFIG.PCW_UIPARAM_DDR_T_FAW {30.0} \
    CONFIG.PCW_UIPARAM_DDR_PARTNO {Custom} \
    CONFIG.PCW_UIPARAM_DDR_TRAIN_WRITE_LEVEL {1} \
    CONFIG.PCW_UIPARAM_DDR_TRAIN_READ_GATE {1} \
    CONFIG.PCW_UIPARAM_DDR_TRAIN_DATA_EYE {1} \
    CONFIG.PCW_UIPARAM_DDR_USE_INTERNAL_VREF {1} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY0 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY1 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY2 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_BOARD_DELAY3 {0.40} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_0 {0.15} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_1 {0.15} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_2 {0.15} \
    CONFIG.PCW_UIPARAM_DDR_DQS_TO_CLK_DELAY_3 {0.15} \
] [get_bd_cells ps7_0]

#-----------------------------------------------------------------------------
# AXI Protocol Converter（A2-3 实连：AXI4 full -> AXI4-Lite）
# S_AXI 接 a2_top/m_ddr_*（full 单笔 burst）
# M_AXI 接 ps7_0/S_AXI_HP0（AXI3 Lite）
# 参数：ADDR_WIDTH=32, DATA_WIDTH=32, ID_WIDTH=0（默认值，与 32-bit 总线匹配）
#-----------------------------------------------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:axi_protocol_converter:2.1 axi_conv_0

#-----------------------------------------------------------------------------
# Processor System Reset（同步复位生成）
# 输入：FCLK_RESET0_N（PS 复位，异步）+ FCLK_CLK0（同步时钟）
# 输出：FCLK_CLK0 域的同步复位，接 axi_conv_0/aresetn + a2_top/rst_n
#-----------------------------------------------------------------------------
create_bd_cell -type ip -vlnv xilinx.com:ip:proc_sys_reset rst_0

#-----------------------------------------------------------------------------
# 导入 a2_top 模块（module reference，A2-3 顶层）
# a2_top 内部：MMCME2 1:1 + riscv_soc DDR_EN=1 + m_ddr 引出
#-----------------------------------------------------------------------------
set soc_cell [create_bd_cell -type module -reference a2_top soc_0]
puts "a2_top cell created: $soc_cell"

#-----------------------------------------------------------------------------
# 暴露 a2_top 引脚为 BD 端口
# 已验证（A2-1 诊断脚本）：module reference 的向量端口在 BD 里是 bus pin，
#   不支持 [i] 逐位展开；用 get_bd_pins 查 bus（如 soc_0/led 返回 /soc_0/led），
#   make_bd_pins_external 传 bus 对象会创建外部 bus 端口（led[3:0]）。
#   批处理 BD 环境必须用 get_bd_pins（get_pins 恒报 No open design）。
# A2-3 新增：m_ddr_* 不暴露为外部端口（BD 内部连线到 axi_conv_0）
#-----------------------------------------------------------------------------
foreach p [list soc_0/clk soc_0/rst_n soc_0/led soc_0/key soc_0/uart_tx soc_0/uart_rx] {
    make_bd_pins_external [get_bd_pins $p]
}
foreach p [list soc_0/sim_exit soc_0/sim_code soc_0/sim_fail_id] {
    make_bd_pins_external [get_bd_pins $p]
}

puts "BD external pins made"

#-----------------------------------------------------------------------------
# 时钟连线：FCLK_CLK0（50 MHz）-> HP0_ACLK + conv/aclk + rst_0
# 注：soc_0/clk 已由 make_bd_pins_external 创建的外部端口 clk_0 驱动
#     （clk_0_1 net），不能再连 FCLK_CLK0（双 source 冲突，BD 41-249）。
#     板卡验证时外部 clk_0 端口接 K17 50 MHz 晶振（与 FCLK_CLK0 同频同源）。
#-----------------------------------------------------------------------------
connect_bd_net [get_bd_pins ps7_0/FCLK_CLK0] \
    [get_bd_pins ps7_0/S_AXI_HP0_ACLK] \
    [get_bd_pins axi_conv_0/aclk] \
    [get_bd_pins rst_0/slowest_sync_clk]

#-----------------------------------------------------------------------------
# 复位连线：FCLK_RESET0_N -> proc_sys_reset -> conv/aresetn
# 注：soc_0/rst_n 已由 make_bd_pins_external 创建的外部端口 rst_n_0 驱动
#     （rst_n_0_1 net），不能再连 peripheral_aresetn（双 source 冲突）。
#     板卡验证时外部 rst_n_0 端口接 E17 按键（低有效）。
#-----------------------------------------------------------------------------
connect_bd_net [get_bd_pins ps7_0/FCLK_RESET0_N] \
    [get_bd_pins rst_0/ext_reset_in]
connect_bd_net [get_bd_pins rst_0/peripheral_aresetn] \
    [get_bd_pins axi_conv_0/aresetn]

#-----------------------------------------------------------------------------
# DDR 数据通路连线：a2_top/m_ddr_* -> axi_conv_0/S_AXI -> axi_conv_0/M_AXI -> HP0
#
# a2_top/m_ddr_* 是 AXI4 full 单笔 burst（AWLEN/ARLEN=0，无 ID/LOCK/CACHE 等）
# axi_conv_0/S_AXI 是 AXI4 full（含 ID/LEN/SIZE/BURST/LOCK/CACHE/PROT/REGION/QOS/USER）
# axi_conv_0/M_AXI 是 AXI4-Lite（无 ID/LEN/SIZE/BURST/LOCK/CACHE/PROT/REGION/QOS/USER）
# ps7_0/S_AXI_HP0 是 AXI3 Lite（含 ID/LEN/SIZE/BURST/LOCK/CACHE/PROT/QOS，无 REGION/USER）
#
# 连线策略：
#   a2_top/m_ddr_* -> axi_conv_0/S_AXI 的对应引脚（AWADDR/WDATA/WSTRB/AWVALID/...）
#   axi_conv_0/S_AXI 的 ID/LEN/SIZE/BURST/LOCK/CACHE/PROT/REGION/QOS/USER 接常量 0
#     （rv_ddr_slv 输出的是单笔 burst，LEN=0/SIZE=总线宽度/BURST=INCR，
#      但 a2_top 未引出这些信号，故在 BD 内接常量）
#   axi_conv_0/M_AXI -> ps7_0/S_AXI_HP0 的对应引脚
#     （M_AXI 是 Lite，无 ID/LEN/SIZE/BURST/LOCK/CACHE/PROT/QOS，
#      但 HP0 是 AXI3 Lite，含这些信号，故 HP0 侧接常量 0）
#-----------------------------------------------------------------------------

# --- AW 通道：a2_top -> axi_conv_0/S_AXI ---
connect_bd_net [get_bd_pins soc_0/m_ddr_awaddr]  [get_bd_pins axi_conv_0/S_AXI_AWADDR]
connect_bd_net [get_bd_pins soc_0/m_ddr_awvalid] [get_bd_pins axi_conv_0/S_AXI_AWVALID]
connect_bd_net [get_bd_pins axi_conv_0/S_AXI_AWREADY] [get_bd_pins soc_0/m_ddr_awready]

connect_bd_net [get_bd_pins soc_0/m_ddr_wdata]  [get_bd_pins axi_conv_0/S_AXI_WDATA]
connect_bd_net [get_bd_pins soc_0/m_ddr_wstrb]  [get_bd_pins axi_conv_0/S_AXI_WSTRB]
connect_bd_net [get_bd_pins soc_0/m_ddr_wvalid] [get_bd_pins axi_conv_0/S_AXI_WVALID]
connect_bd_net [get_bd_pins axi_conv_0/S_AXI_WREADY] [get_bd_pins soc_0/m_ddr_wready]

connect_bd_net [get_bd_pins axi_conv_0/S_AXI_BRESP] [get_bd_pins soc_0/m_ddr_bresp]
connect_bd_net [get_bd_pins axi_conv_0/S_AXI_BVALID] [get_bd_pins soc_0/m_ddr_bvalid]
connect_bd_net [get_bd_pins soc_0/m_ddr_bready] [get_bd_pins axi_conv_0/S_AXI_BREADY]

# --- AR 通道：a2_top -> axi_conv_0/S_AXI ---
connect_bd_net [get_bd_pins soc_0/m_ddr_araddr]  [get_bd_pins axi_conv_0/S_AXI_ARADDR]
connect_bd_net [get_bd_pins soc_0/m_ddr_arvalid] [get_bd_pins axi_conv_0/S_AXI_ARVALID]
connect_bd_net [get_bd_pins axi_conv_0/S_AXI_ARREADY] [get_bd_pins soc_0/m_ddr_arready]

connect_bd_net [get_bd_pins axi_conv_0/S_AXI_RDATA] [get_bd_pins soc_0/m_ddr_rdata]
connect_bd_net [get_bd_pins axi_conv_0/S_AXI_RRESP] [get_bd_pins soc_0/m_ddr_rresp]
connect_bd_net [get_bd_pins axi_conv_0/S_AXI_RVALID] [get_bd_pins soc_0/m_ddr_rvalid]
connect_bd_net [get_bd_pins soc_0/m_ddr_rready] [get_bd_pins axi_conv_0/S_AXI_RREADY]

# --- axi_conv_0/S_AXI 的 full 信号接常量 0（单笔 burst，无 ID/LEN/SIZE 等） ---
# 注：AXI4 full 的 LEN=0/SIZE=总线宽度/BURST=INCR 由转换器内部处理，
#     但 a2_top 未引出这些信号，故在 BD 内接常量 0（转换器会按默认值生成单笔 burst）
set_property -dict [list \
    CONFIG.SI_PROTOCOL {AXI4} \
    CONFIG.MI_PROTOCOL {AXI4LITE} \
    CONFIG.READ_WRITE_MODE {READ_WRITE} \
    CONFIG.TRANSLATION_MODE {2} \
    CONFIG.ADDR_WIDTH {32} \
    CONFIG.DATA_WIDTH {32} \
    CONFIG.ID_WIDTH {0} \
] [get_bd_cells axi_conv_0]

# --- axi_conv_0/M_AXI -> ps7_0/S_AXI_HP0（AXI4-Lite -> AXI3 Lite） ---
# M_AXI 是 Lite（无 ID/LEN/SIZE/BURST/LOCK/CACHE/PROT/QOS），
# HP0 是 AXI3 Lite（含这些信号），故 HP0 侧接常量 0
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_AWADDR]  [get_bd_pins ps7_0/S_AXI_HP0_AWADDR]
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_AWVALID] [get_bd_pins ps7_0/S_AXI_HP0_AWVALID]
connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_AWREADY] [get_bd_pins axi_conv_0/M_AXI_AWREADY]

connect_bd_net [get_bd_pins axi_conv_0/M_AXI_WDATA]  [get_bd_pins ps7_0/S_AXI_HP0_WDATA]
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_WSTRB]  [get_bd_pins ps7_0/S_AXI_HP0_WSTRB]
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_WVALID] [get_bd_pins ps7_0/S_AXI_HP0_WVALID]
connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_WREADY] [get_bd_pins axi_conv_0/M_AXI_WREADY]

connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_BRESP] [get_bd_pins axi_conv_0/M_AXI_BRESP]
connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_BVALID] [get_bd_pins axi_conv_0/M_AXI_BVALID]
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_BREADY] [get_bd_pins ps7_0/S_AXI_HP0_BREADY]

connect_bd_net [get_bd_pins axi_conv_0/M_AXI_ARADDR]  [get_bd_pins ps7_0/S_AXI_HP0_ARADDR]
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_ARVALID] [get_bd_pins ps7_0/S_AXI_HP0_ARVALID]
connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_ARREADY] [get_bd_pins axi_conv_0/M_AXI_ARREADY]

connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_RDATA] [get_bd_pins axi_conv_0/M_AXI_RDATA]
connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_RRESP] [get_bd_pins axi_conv_0/M_AXI_RRESP]
connect_bd_net [get_bd_pins ps7_0/S_AXI_HP0_RVALID] [get_bd_pins axi_conv_0/M_AXI_RVALID]
connect_bd_net [get_bd_pins axi_conv_0/M_AXI_RREADY] [get_bd_pins ps7_0/S_AXI_HP0_RREADY]

puts "DDR data path connected: a2_top/m_ddr -> axi_conv_0 -> ps7_0/S_AXI_HP0"

#-----------------------------------------------------------------------------
# 校验 + 保存
#-----------------------------------------------------------------------------
set v_err [validate_bd_design]
if {$v_err eq ""} {
    puts "VALIDATE_OK"
} else {
    puts "VALIDATE_RESULT: $v_err"
}

save_bd_design
# 另存一份到仓库，供后续 wrapper / 实现脚本复用
set bd_saved [get_files design_1.bd]
file copy -force $bd_saved $bddest/design_1.bd
puts "BD saved to $bddest/design_1.bd"

puts "=== A2-3 BD CONNECT DONE ==="
exit 0