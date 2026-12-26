//============================================================================
// riscv_soc.v - SoC 顶层：RV32IM 核 + AXI4-Lite 互连 + BRAM + 外设
//
// 地址映射（4 KB 粒度译码）：
//   0x0000_0000 - 0x0000_FFFF : BRAM 64 KB（数据端口经 AXI4-Lite）
//   0x1000_0000 - 0x1000_0FFF : UART0
//   0x1000_1000 - 0x1000_1FFF : GPIO
//   0x1000_2000 - 0x1000_2FFF : CLINT
//   0x4000_0000 - 0x4FFF_FFFF : DDR（256 MB，经 ddr_if 引出到 PL 顶层）
//   0xF000_0000               : 仿真退出口（仅 SIM_EXIT_EN=1）
//   0xF010_0000 - 0xF010_FFFF : GP0 mailbox（PS<->PL 控制面，rv_gp0_mailbox.v）
//   0xF020_0000 - 0xF020_FFFF : IRQ aggregator（P9 中断聚合器，rv_irq_agg.v）
//   其它                       : DECERR
//
// 取指走 BRAM 端口 A（固定 1 拍延迟，不占总线），数据走 AXI4-Lite。
//
// DDR 接口（DDR_EN=1 时有效）：
//   m_ddr_* 为 AXI4 full 单笔 burst 主口（AWLEN/ARLEN=0），引出到
//   PL 顶层接 axi_protocol_converter -> PS S_AXI_HP0。
//   DDR_EN=0 时该窗口仍被译码占用，但无物理通路（仿真可忽略）。
//============================================================================
`include "riscv_defs.vh"

module riscv_soc #(
    parameter [31:0] RESET_PC    = 32'h0000_0000,
    parameter        SIM_EXIT_EN = 1'b1,
    parameter        DDR_EN      = 1'b0
)(
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- 板载 IO ----------------
    output wire [3:0]  led,
    input  wire [3:0]  key,
    output wire        uart_tx,
    input  wire        uart_rx,

    // ---------------- 仿真控制 ----------------
    output wire        sim_exit,
    output wire [31:0] sim_code,
    output wire [31:0] sim_fail_id,

    // ---------------- 板级软复位请求（写 0xF000_0008 bit0=1 触发） --------
    // a2_top 用它把 SoC 拉回复位：DDR 预填完成后再放行 SoC 开跑，消除竞态。
    output wire        soc_rst_req,

    // ---------------- DDR 主口（DDR_EN=1 时连接） ----------------
    output wire [31:0] m_ddr_awaddr,
    output wire        m_ddr_awvalid,
    input  wire        m_ddr_awready,
    output wire [31:0] m_ddr_wdata,
    output wire [3:0]  m_ddr_wstrb,
    output wire        m_ddr_wvalid,
    input  wire        m_ddr_wready,
    input  wire [1:0]  m_ddr_bresp,
    input  wire        m_ddr_bvalid,
    output wire        m_ddr_bready,
    output wire [31:0] m_ddr_araddr,
    output wire        m_ddr_arvalid,
    input  wire        m_ddr_arready,
    input  wire [31:0] m_ddr_rdata,
    input  wire [1:0]  m_ddr_rresp,
    input  wire        m_ddr_rvalid,
    output wire        m_ddr_rready,
    // ---------------- GP0 mailbox 从口（PS M_AXI_GP0 -> axi_protocol_converter） --------
    // AXI4-Lite slave：PS 侧地址 0x4000_00xx；SoC 内核侧视图为 0xF010_00xx（demux index 6）
    input  wire [31:0] gp0_awaddr,
    input  wire        gp0_awvalid,
    output wire        gp0_awready,
    input  wire [31:0] gp0_wdata,
    input  wire [3:0]  gp0_wstrb,
    input  wire        gp0_wvalid,
    output wire        gp0_wready,
    output wire [1:0]  gp0_bresp,
    output wire        gp0_bvalid,
    input  wire        gp0_bready,
    input  wire [31:0] gp0_araddr,
    input  wire        gp0_arvalid,
    output wire        gp0_arready,
    output wire [31:0] gp0_rdata,
    output wire [1:0]  gp0_rresp,
    output wire        gp0_rvalid,
    input  wire        gp0_rready
);

    //========================================================================
    // 核 <-> 存储 / 总线
    //========================================================================
    wire [31:0] imem_addr, imem_rdata;

    wire [31:0] d_addr, d_wdata;
    wire        d_req, d_we;
    reg  [31:0] d_rdata;
    reg         d_ack;

    // D-cache <-> AXI 主桥
    wire        x_ack;
    wire [31:0] x_rdata;
    reg         x_req, x_we;
    reg  [31:0] x_addr, x_wdata;
    reg  [3:0]  x_be;
    wire [3:0]  d_be;

    // 性能计数器观测
    wire        commit_valid, commit_rd_we;
    wire [31:0] commit_pc, commit_instr, commit_rd_data;
    wire [4:0]  commit_rd;

    wire [31:0] m_awaddr, m_wdata, m_araddr, m_rdata;
    wire        m_awvalid, m_awready;
    wire [3:0]  m_wstrb;
    wire        m_wvalid, m_wready;
    wire [1:0]  m_bresp;
    wire        m_bvalid, m_bready;
    wire        m_arvalid, m_arready;
    wire [1:0]  m_rresp;
    wire        m_rvalid, m_rready;

    //========================================================================
    // 地址译码（独热，8 从机：BRAM/UART/GPIO/CLINT/DDR/misc/mailbox/irq_agg）
    //   index 5 = misc slave（仿真退出 + JTAG 调试字节口 + 性能剖析开关）
    //   index 6 = GP0 mailbox（PS<->PL 控制面，0xF010_0000 页）
    //   index 7 = IRQ aggregator（P9，0xF020_0000 页）
    //   注：原版本把 0xF000_0000 漏译到"未映射"，导致 DBG_TX 写不生效
    //       （任务 #41 板卡验证实测发现），现补上该分支。
    //========================================================================
    function [7:0] sel_of;
        input [31:0] a;
        begin
            if (a[31:28] == 4'h0) begin
                sel_of = 8'b00000001;                 // BRAM（0x0xxx_xxxx）
            end else if (a[31:16] == 16'h1000) begin
                case (a[15:12])
                    4'h0:    sel_of = 8'b00000010;     // UART
                    4'h1:    sel_of = 8'b00000100;     // GPIO
                    4'h2:    sel_of = 8'b00001000;     // CLINT
                    default: sel_of = 8'b00100000;     // 未映射
                endcase
            end else if (a[31:28] == 4'h4) begin
                // DDR 窗口（0x4xxx_xxxx，256 MB）。DDR_EN 门控：
                // DDR_EN=0 时无物理通路，译码到未映射（misc 返回 DECERR），
                // 避免访问挂死在悬空主口的 rv_ddr_slv 上
                if (DDR_EN) sel_of = 8'b00010000;
                else        sel_of = 8'b00100000;
            end else if (a[31:16] == 16'hF010) begin
                sel_of = 8'b01000000;                 // GP0 mailbox（0xF010_0000 页）
            end else if (a[31:16] == 16'hF020) begin
                sel_of = 8'b10000000;                 // P9 IRQ 聚合器（0xF020_0000 页）
            end else if (a[31:28] == 4'hF) begin
                sel_of = 8'b00100000;                 // misc（0xF000_0000：sim_exit/dbg_tx/prof）
            end else begin
                sel_of = 8'b00100000;                 // 未映射
            end
        end
    endfunction

    wire [7:0] aw_sel = sel_of(m_awaddr);
    wire [7:0] ar_sel = sel_of(m_araddr);

    //========================================================================
    // 解复用器端口
    //========================================================================
    wire [8*32-1:0] s_awaddr, s_wdata, s_araddr, s_rdata;
    wire [8*4-1:0]  s_wstrb;
    wire [8*2-1:0]  s_bresp, s_rresp;
    wire [7:0]      s_awvalid, s_awready;
    wire [7:0]      s_wvalid,  s_wready;
    wire [7:0]      s_bvalid,  s_bready;
    wire [7:0]      s_arvalid, s_arready;
    wire [7:0]      s_rvalid,  s_rready;

    //========================================================================
    // 各从机握手汇聚
    //========================================================================
    // index 0 : BRAM
    wire        bram_awready, bram_wready, bram_bvalid, bram_arready, bram_rvalid;
    wire [31:0] bram_slv_rdata;

    // index 1 : UART
    wire        uart_awready, uart_wready, uart_bvalid, uart_arready, uart_rvalid;
    wire [31:0] uart_rdata;
    wire [1:0]  uart_bresp, uart_rresp;

    // index 2 : GPIO
    wire        gpio_awready, gpio_wready, gpio_bvalid, gpio_arready, gpio_rvalid;
    wire [31:0] gpio_rdata;
    wire [1:0]  gpio_bresp, gpio_rresp;

    // index 3 : CLINT
    wire        clint_awready, clint_wready, clint_bvalid, clint_arready, clint_rvalid;
    wire [31:0] clint_rdata;
    wire [1:0]  clint_bresp, clint_rresp;

    // index 4 : DDR
    wire        ddr_awready, ddr_wready, ddr_bvalid, ddr_arready, ddr_rvalid;
    wire [31:0] ddr_rdata;
    wire [1:0]  ddr_bresp, ddr_rresp;

    // index 5 : 未映射
    wire        misc_awready, misc_wready, misc_bvalid, misc_arready, misc_rvalid;
    wire [31:0] misc_rdata;
    wire [1:0]  misc_bresp, misc_rresp;

    // index 6 : GP0 mailbox
    wire        mb_awready, mb_wready, mb_bvalid, mb_arready, mb_rvalid;
    wire [31:0] mb_rdata;
    wire [1:0]  mb_bresp, mb_rresp;

    // index 7 : P9 IRQ 聚合器
    wire        agg_awready, agg_wready, agg_bvalid, agg_arready, agg_rvalid;
    wire [31:0] agg_rdata;
    wire [1:0]  agg_bresp, agg_rresp;

    assign s_awready = {agg_awready, mb_awready, misc_awready, ddr_awready, clint_awready, gpio_awready, uart_awready, bram_awready};
    assign s_wready  = {agg_wready, mb_wready,  misc_wready,  ddr_wready,  clint_wready,  gpio_wready,  uart_wready,  bram_wready};
    assign s_arready = {agg_arready, mb_arready, misc_arready, ddr_arready, clint_arready, gpio_arready, uart_arready, bram_arready};

    assign s_bvalid  = {agg_bvalid, mb_bvalid,  misc_bvalid,  ddr_bvalid,  clint_bvalid,  gpio_bvalid,  uart_bvalid,  bram_bvalid};
    assign s_rvalid  = {agg_rvalid, mb_rvalid,  misc_rvalid,  ddr_rvalid,  clint_rvalid,  gpio_rvalid,  uart_rvalid,  bram_rvalid};

    assign s_bresp   = {agg_bresp, mb_bresp, misc_bresp, ddr_bresp, clint_bresp, gpio_bresp, uart_bresp, 2'b00};
    assign s_rresp   = {agg_rresp, mb_rresp, misc_rresp, ddr_rresp, clint_rresp, gpio_rresp, uart_rresp, 2'b00};
    assign s_rdata   = {agg_rdata, mb_rdata, misc_rdata, ddr_rdata, clint_rdata, gpio_rdata, uart_rdata, bram_slv_rdata};

    //========================================================================
    // BRAM 数据端口
    //========================================================================
    wire [13:0] bram_b_addr;
    wire        bram_b_en, bram_b_we;
    wire [3:0]  bram_b_be;
    wire [31:0] bram_b_wdata, bram_b_rdata;

    //========================================================================
    // 中断
    //========================================================================
    // P9: 五源经 rv_irq_agg 聚合为单线接核 irq_ext；CLINT timer 保持直连
    //       irq_timer 不进聚合器（最小内核 tick 依赖）。保留源接 0。
    wire clint_irq, uart_irq;
    wire agg_irq;
    wire evt_uart_rx, evt_dma, evt_mb, evt_cache_maint, evt_gpio_edge;
    wire [7:0] irq_evt_bus = {3'b000, evt_gpio_edge, evt_cache_maint,
                              evt_mb, evt_dma, evt_uart_rx};
    assign evt_uart_rx = uart_irq;                 // P9: UART 单字符接收脉冲（原 irq_ext 语义由聚合器 bit0 接管）

    //========================================================================
    // P5: DMA 引擎互联线网（rv_dma + rv_ddr_arb + BRAM 端口 mux）
    //   owner A = rv_ddr_slv（CPU 侧），owner D = rv_dma；
    //   共享口经 rv_ddr_arb sh_* 直连顶层 m_ddr_*（S_AXI_HP0）
    //========================================================================
    wire [31:0] da_awaddr;
    wire        da_awvalid, da_awready;
    wire [31:0] da_wdata;
    wire [3:0]  da_wstrb;
    wire        da_wvalid, da_wready;
    wire [1:0]  da_bresp;
    wire        da_bvalid, da_bready;
    wire [31:0] da_araddr;
    wire        da_arvalid, da_arready;
    wire [31:0] da_rdata;
    wire [1:0]  da_rresp;
    wire        da_rvalid, da_rready;

    wire [31:0] dm_awaddr;
    wire        dm_awvalid, dm_awready;
    wire [31:0] dm_wdata;
    wire [3:0]  dm_wstrb;
    wire        dm_wvalid, dm_wready;
    wire [1:0]  dm_bresp;
    wire        dm_bvalid, dm_bready;
    wire [31:0] dm_araddr;
    wire        dm_arvalid, dm_arready;
    wire [31:0] dm_rdata;
    wire [1:0]  dm_rresp;
    wire        dm_rvalid, dm_rready;

    wire [13:0] dma_b_addr;
    wire        dma_b_req, dma_b_we, dma_b_launch, dma_b_rvalid;
    wire [31:0] dma_b_wdata, dma_b_rdata;

    wire [13:0] mx_p_addr;
    wire        mx_p_en, mx_p_we;
    wire [3:0]  mx_p_be;
    wire [31:0] mx_p_wdata;

    // DMA 寄存器窗口命中（misc 页空闲区 0xF000_0060..0x007C）；
    // cache FSM 在 DC_IDLE 内联拦截读写（仿 cache-maint 先例）
    wire        dma_win_hit = (d_addr[31:8] == 24'hF00000) &&
                              (d_addr[7:0] >= 8'h60) && (d_addr[7:0] <= 8'h7C);
    wire [31:0] dma_reg_rdata;

    // P6: CNN 加速器寄存器窗口命中（misc 页空闲区 0xF000_0080..0x00FF）；
    //   cache FSM 在 DC_IDLE 内联拦截读写（仿 P5 DMA 先例）
    wire        cnn_win_hit = (d_addr[31:8] == 24'hF00000) &&
                              (d_addr[7:0] >= 8'h80) && (d_addr[7:0] <= 8'hFF);
    wire [31:0] cnn_reg_rdata;

    //========================================================================
    // 调试观测：master 状态 + DDR 从机握手计数（读 0xF000_0020）
    //   [31]     master 超时粘滞
    //   [30:28]  master 状态机状态
    //   [27:24]  保留
    //   [23:0]   ddr_slv 握手计数 {b,w,aw,r,m_ar,ar} 各 4 位
    //========================================================================
    wire [2:0]  mst_state;
    wire        mst_timeout;
    wire [23:0] ddr_cnts;
    wire [31:0] ddr_stat = {mst_timeout, 4'b0000, mst_state, ddr_cnts};
    wire [31:0] ddr_araddr;

    //========================================================================
    // 核
    //========================================================================
    riscv_core #(
        .RESET_PC (RESET_PC)
    ) u_core (
        .clk         (clk),
        .rst_n       (rst_n),
        .imem_addr   (imem_addr),
        .imem_rdata  (imem_rdata),
        .dmem_addr   (d_addr),
        .dmem_req    (d_req),
        .dmem_we     (d_we),
        .dmem_be     (d_be),
        .dmem_wdata  (d_wdata),
        .dmem_ack    (d_ack),
        .dmem_rdata  (d_rdata),
        .irq_timer   (clint_irq),
        .irq_ext     (agg_irq),
        .commit_valid   (commit_valid),
        .commit_pc      (commit_pc),
        .commit_instr   (commit_instr),
        .commit_rd_we   (commit_rd_we),
        .commit_rd      (commit_rd),
        .commit_rd_data (commit_rd_data)
    );

    //========================================================================
    // 性能计数器（只读，经 misc slave 0xF000_0030..0x0048 读出）
    //   perf0 mcycle / perf1 minstret / perf2 DDR 访问数 / perf3 DDR 等待周期
    //   perf4 分支数 / perf5 DDR 读 / perf6 DDR 写
    //========================================================================
    reg [31:0] cnt_mcycle, cnt_minstret, cnt_ddr_acc, cnt_ddr_wait;
    reg [31:0] cnt_branch, cnt_ddr_rd, cnt_ddr_wr;
    reg        ddr_pend;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            cnt_mcycle   <= 32'd0;
            cnt_minstret <= 32'd0;
            cnt_ddr_acc  <= 32'd0;
            cnt_ddr_wait <= 32'd0;
            cnt_branch   <= 32'd0;
            cnt_ddr_rd   <= 32'd0;
            cnt_ddr_wr   <= 32'd0;
            ddr_pend     <= 1'b0;
        end else begin
            cnt_mcycle <= cnt_mcycle + 32'd1;
            if (commit_valid) begin
                cnt_minstret <= cnt_minstret + 32'd1;
                if (commit_instr[6:0] == 7'h63)
                    cnt_branch <= cnt_branch + 32'd1;
            end
            if (ddr_pend)
                cnt_ddr_wait <= cnt_ddr_wait + 32'd1;
            if (d_req && (d_addr[31:28] == 4'h4) && !ddr_pend) begin
                cnt_ddr_acc <= cnt_ddr_acc + 32'd1;
                if (d_we) cnt_ddr_wr <= cnt_ddr_wr + 32'd1;
                else      cnt_ddr_rd <= cnt_ddr_rd + 32'd1;
                ddr_pend <= 1'b1;
            end
            if (d_ack)
                ddr_pend <= 1'b0;
        end
    end

    //========================================================================
    // D-cache：仅缓存 DDR 窗口 0x4xxx_xxxx，绕过 0x4000_0xxx（魔数/预填区）
    //   512 项直接映射、字粒度、写回写分配。索引 addr[10:2]，tag addr[31:11]。
    //   命中 2 拍；缺失时先写回脏字（可选）再填充。
    //   写 0xF000_0054：bit0=flush 脏行，bit1=invalidate 有效行；写应答等待扫描完成。
    //========================================================================
    localparam [3:0] DC_IDLE       = 4'd0, DC_CHECK       = 4'd1,
                     DC_WB         = 4'd2, DC_FILL        = 4'd3,
                     DC_BYPASS     = 4'd4, DC_MAINT_WAIT  = 4'd5,
                     DC_MAINT_SCAN = 4'd6, DC_MAINT_NEXT  = 4'd7,
                     DC_MAINT_WB   = 4'd8;

    localparam [31:0] DCACHE_MAINT_CMD_ADDR = 32'hF000_0054;
    localparam [31:0] DCACHE_MAINT_STS_ADDR = 32'hF000_0058;

    reg [3:0]  dc_st;
    reg [31:0] dc_addr, dc_wdata;
    reg [3:0]  dc_be;
    reg        dc_we;
    reg [8:0]  dc_idx;
    reg [31:0] dc_rdata;
    reg [22:0] dc_rtag;              // {dirty, valid, tag[20:0]}
    reg [31:0] dc_hit, dc_miss;
    reg [1:0]  dc_maint_op;          // bit0=flush, bit1=invalidate
    reg [31:0] dc_maint_status;      // bit0=busy, bit1=done
    reg [31:0] dc_maint_wb_addr, dc_maint_wb_data;

    // P9: cache 维护完成脉冲——dc_maint_status bit1 上升沿检测。
    //   FSM 三处置位点（op==0 立即完成 / SCAN 末行 / WB 末行）统一捕获，
    //   不改动 FSM 逻辑本身。
    reg  dc_maint_done_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) dc_maint_done_q <= 1'b0;
        else        dc_maint_done_q <= dc_maint_status[1];
    end
    wire cache_maint_done_pulse = dc_maint_status[1] && !dc_maint_done_q;
    assign evt_cache_maint = cache_maint_done_pulse; // P9: 聚合器 bit3（维护完成上升沿）

    reg [31:0] dc_data [0:511];
    reg [22:0] dc_tag  [0:511];

    integer dc_i;
    initial begin
        for (dc_i = 0; dc_i < 512; dc_i = dc_i + 1)
            dc_tag[dc_i] = 23'd0;
    end

    wire [8:0] dc_rd_idx    = (dc_st == DC_IDLE) ? d_addr[10:2] : dc_idx;
    // 仅缓存 DDR 窗口 0x4xxx_xxxx，精确旁路魔数/预填页 0x4000_0xxx（addr[31:12]==20'h40000）。
    // 旧写法 addr[15:12]!=0 会连带旁路 0x400X_0xxx（X!=0）各页，宽于文件头与仓库文档口径；
    // 2026-12-13 review F9 收紧。对全部已验收配置功能等价（.ddr_data@0x40002000 仍缓存、
    // 魔数页 0x4000_00F0 仍旁路），待下次板级跑覆盖确认。
    wire       dc_cacheable = (d_addr[31:28] == 4'h4) && (d_addr[31:12] != 20'h40000);

    wire [31:0] dc_merged_hit = {
        dc_be[3] ? dc_wdata[31:24] : dc_rdata[31:24],
        dc_be[2] ? dc_wdata[23:16] : dc_rdata[23:16],
        dc_be[1] ? dc_wdata[15:8]  : dc_rdata[15:8],
        dc_be[0] ? dc_wdata[7:0]   : dc_rdata[7:0]};

    wire [31:0] dc_merged_fill = {
        dc_be[3] ? dc_wdata[31:24] : x_rdata[31:24],
        dc_be[2] ? dc_wdata[23:16] : x_rdata[23:16],
        dc_be[1] ? dc_wdata[15:8]  : x_rdata[15:8],
        dc_be[0] ? dc_wdata[7:0]   : x_rdata[7:0]};

    wire       dc_hit_now  = (dc_st == DC_CHECK) && dc_rtag[21]
                             && (dc_rtag[20:0] == dc_addr[31:11]);
    wire       dc_data_we  = (dc_st == DC_CHECK && dc_hit_now && dc_we)
                             || (dc_st == DC_FILL && x_ack);
    wire       dc_maint_wb_needed = dc_maint_op[0] && dc_rtag[22] && dc_rtag[21];
    wire       dc_maint_inv_we = (dc_st == DC_MAINT_SCAN) && dc_maint_op[1]
                                 && !dc_maint_wb_needed;
    wire       dc_maint_wb_done = (dc_st == DC_MAINT_WB) && x_ack;
    wire       dc_tag_we = dc_data_we || dc_maint_inv_we || dc_maint_wb_done;
    wire [8:0] dc_wr_idx = dc_idx;
    wire [31:0] dc_wr_data = (dc_st == DC_FILL)
                             ? (dc_we ? dc_merged_fill : x_rdata)
                             : dc_merged_hit;
    wire [22:0] dc_wr_tag = (dc_st == DC_FILL)
                            ? {dc_we, 1'b1, dc_addr[31:11]}
                            : (dc_st == DC_CHECK)
                              ? {1'b1, 1'b1, dc_addr[31:11]}
                              : (dc_st == DC_MAINT_SCAN)
                                ? 23'd0
                                : (dc_maint_op[1]
                                   ? 23'd0
                                   : {1'b0, dc_rtag[21], dc_rtag[20:0]});

    // 简单双端口：同步读 + 同步写，放在同一 always 块以便 BRAM 推断。
    // 维护扫描通过 WAIT/NEXT 状态对齐同步读出的 tag/data。
    always @(posedge clk) begin
        dc_rdata <= dc_data[dc_rd_idx];
        dc_rtag  <= dc_tag[dc_rd_idx];
        if (dc_data_we)
            dc_data[dc_wr_idx] <= dc_wr_data;
        if (dc_tag_we)
            dc_tag[dc_wr_idx] <= dc_wr_tag;
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dc_st             <= DC_IDLE;
            dc_addr           <= 32'd0;
            dc_wdata          <= 32'd0;
            dc_be             <= 4'd0;
            dc_we             <= 1'b0;
            dc_idx            <= 9'd0;
            dc_hit            <= 32'd0;
            dc_miss           <= 32'd0;
            dc_maint_op       <= 2'd0;
            dc_maint_status   <= 32'd0;
            dc_maint_wb_addr  <= 32'd0;
            dc_maint_wb_data  <= 32'd0;
            d_ack             <= 1'b0;
            d_rdata           <= 32'd0;
        end else begin
            d_ack <= 1'b0;
            case (dc_st)
                DC_IDLE: begin
                    if (d_req) begin
                        dc_addr  <= d_addr;
                        dc_wdata <= d_wdata;
                        dc_be    <= d_be;
                        dc_we    <= d_we;
                        dc_idx   <= d_addr[10:2];
                        if (d_we && (d_addr == DCACHE_MAINT_CMD_ADDR)) begin
                            dc_maint_op     <= d_wdata[1:0];
                            dc_maint_status <= 32'h0000_0001;
                            dc_idx          <= 9'd0;
                            if (d_wdata[1:0] == 2'b00) begin
                                dc_maint_status <= 32'h0000_0002;
                                d_rdata         <= 32'd0;
                                d_ack           <= 1'b1;
                                dc_st           <= DC_IDLE;
                            end else begin
                                dc_st <= DC_MAINT_WAIT;
                            end
                        end else if (!d_we && (d_addr == DCACHE_MAINT_STS_ADDR)) begin
                            d_rdata <= dc_maint_status;
                            d_ack   <= 1'b1;
                            dc_st   <= DC_IDLE;
                        end else if (dma_win_hit && !d_we) begin
                            // P5: DMA 寄存器窗口读（rv_dma 内组合 rdata mux）
                            d_rdata <= dma_reg_rdata;
                            d_ack   <= 1'b1;
                            dc_st   <= DC_IDLE;
                        end else if (dma_win_hit && d_we) begin
                            // P5: DMA 寄存器窗口写（单拍采样；非全字节写由
                            // rv_dma 内部 reg_be==4'hF 过滤，此处一律 ack 防挂死）
                            d_ack   <= 1'b1;
                            dc_st   <= DC_IDLE;
                        end else if (cnn_win_hit && !d_we) begin
                            // P6: CNN 寄存器窗口读（rv_cnn 内组合 rdata mux）
                            d_rdata <= cnn_reg_rdata;
                            d_ack   <= 1'b1;
                            dc_st   <= DC_IDLE;
                        end else if (cnn_win_hit && d_we) begin
                            // P6: CNN 寄存器窗口写（单拍采样；非全字写由
                            // rv_cnn 内部 cfg_we 过滤，此处一律 ack 防挂死）
                            d_ack   <= 1'b1;
                            dc_st   <= DC_IDLE;
                        end else begin
                            dc_st <= dc_cacheable ? DC_CHECK : DC_BYPASS;
                        end
                    end
                end
                DC_CHECK: begin
                    if (dc_hit_now) begin
                        dc_hit <= dc_hit + 32'd1;
                        d_rdata <= dc_we ? dc_merged_hit : dc_rdata;
                        d_ack   <= 1'b1;
                        dc_st   <= DC_IDLE;
                    end else begin
                        dc_miss <= dc_miss + 32'd1;
                        dc_st   <= dc_rtag[22] ? DC_WB : DC_FILL;
                    end
                end
                DC_WB: if (x_ack) dc_st <= DC_FILL;
                DC_FILL: begin
                    if (x_ack) begin
                        d_rdata <= dc_we ? dc_merged_fill : x_rdata;
                        d_ack   <= 1'b1;
                        dc_st   <= DC_IDLE;
                    end
                end
                DC_BYPASS: begin
                    if (x_ack) begin
                        d_rdata <= x_rdata;
                        d_ack   <= 1'b1;
                        dc_st   <= DC_IDLE;
                    end
                end
                DC_MAINT_WAIT: begin
                    // One read-clock before examining line zero in the synchronous arrays.
                    dc_st <= DC_MAINT_SCAN;
                end
                DC_MAINT_SCAN: begin
                    if (dc_maint_wb_needed) begin
                        dc_maint_wb_addr <= {dc_rtag[20:0], dc_idx, 2'b00};
                        dc_maint_wb_data <= dc_rdata;
                        dc_st <= DC_MAINT_WB;
                    end else if (dc_idx == 9'd511) begin
                        dc_maint_status <= 32'h0000_0002;
                        d_rdata         <= 32'd0;
                        d_ack           <= 1'b1;
                        dc_st           <= DC_IDLE;
                    end else begin
                        dc_idx <= dc_idx + 9'd1;
                        dc_st  <= DC_MAINT_NEXT;
                    end
                end
                DC_MAINT_WB: begin
                    if (x_ack) begin
                        if (dc_idx == 9'd511) begin
                            dc_maint_status <= 32'h0000_0002;
                            d_rdata         <= 32'd0;
                            d_ack           <= 1'b1;
                            dc_st           <= DC_IDLE;
                        end else begin
                            dc_idx <= dc_idx + 9'd1;
                            dc_st  <= DC_MAINT_NEXT;
                        end
                    end
                end
                DC_MAINT_NEXT: dc_st <= DC_MAINT_SCAN;
                default: dc_st <= DC_IDLE;
            endcase
        end
    end

    always @(*) begin
        x_req   = 1'b0;
        x_we    = 1'b0;
        x_addr  = dc_addr;
        x_be    = 4'hF;
        x_wdata = dc_wdata;
        case (dc_st)
            DC_WB: begin
                x_req   = 1'b1;
                x_we    = 1'b1;
                x_be    = 4'hF;
                x_addr  = {dc_rtag[20:0], dc_idx, 2'b00};
                x_wdata = dc_rdata;
            end
            DC_FILL: begin
                x_req   = 1'b1;
                x_we    = 1'b0;
                x_be    = 4'hF;
                x_addr  = {dc_addr[31:2], 2'b00};
            end
            DC_BYPASS: begin
                x_req   = 1'b1;
                x_we    = dc_we;
                x_be    = dc_be;
                x_addr  = dc_addr;
            end
            DC_MAINT_WB: begin
                x_req   = 1'b1;
                x_we    = 1'b1;
                x_be    = 4'hF;
                x_addr  = dc_maint_wb_addr;
                x_wdata = dc_maint_wb_data;
            end
            default: ;
        endcase
        // 关键：主桥的 ack 比回到 IDLE 早一拍。ack 当拍必须撤销 req，
        // 否则主桥会在 IDLE 把同一个请求再发一次（实测 UART 字符翻倍、
        // WB→FILL 会用写回地址发起错误的填充）。
        x_req = x_req && !x_ack;
    end

    //========================================================================
    // 主桥
    //========================================================================
    rv_axi_lite_master u_master (
        .clk       (clk),
        .rst_n     (rst_n),
        .req       (x_req),
        .we        (x_we),
        .addr      (x_addr),
        .strb      (x_be),
        .wdata     (x_wdata),
        .ack       (x_ack),
        .rdata     (x_rdata),
        .m_awaddr  (m_awaddr),
        .m_awvalid (m_awvalid),
        .m_awready (m_awready),
        .m_wdata   (m_wdata),
        .m_wstrb   (m_wstrb),
        .m_wvalid  (m_wvalid),
        .m_wready  (m_wready),
        .m_bresp   (m_bresp),
        .m_bvalid  (m_bvalid),
        .m_bready  (m_bready),
        .m_araddr  (m_araddr),
        .m_arvalid (m_arvalid),
        .m_arready (m_arready),
        .m_rdata   (m_rdata),
        .m_rresp   (m_rresp),
        .m_rvalid  (m_rvalid),
        .m_rready  (m_rready),
        .dbg_state   (mst_state),
        .dbg_timeout (mst_timeout)
    );

    //========================================================================
    // 解复用
    //========================================================================
    rv_axi_lite_demux #(
        .N (8)
    ) u_demux (
        .aw_sel   (aw_sel),
        .ar_sel   (ar_sel),
        .m_awaddr (m_awaddr),
        .m_awvalid(m_awvalid),
        .m_awready(m_awready),
        .m_wdata  (m_wdata),
        .m_wstrb  (m_wstrb),
        .m_wvalid (m_wvalid),
        .m_wready (m_wready),
        .m_bresp  (m_bresp),
        .m_bvalid (m_bvalid),
        .m_bready (m_bready),
        .m_araddr (m_araddr),
        .m_arvalid(m_arvalid),
        .m_arready(m_arready),
        .m_rdata  (m_rdata),
        .m_rresp  (m_rresp),
        .m_rvalid (m_rvalid),
        .m_rready (m_rready),
        .s_awaddr (s_awaddr),
        .s_awvalid(s_awvalid),
        .s_awready(s_awready),
        .s_wdata  (s_wdata),
        .s_wstrb  (s_wstrb),
        .s_wvalid (s_wvalid),
        .s_wready (s_wready),
        .s_bresp  (s_bresp),
        .s_bvalid (s_bvalid),
        .s_bready (s_bready),
        .s_araddr (s_araddr),
        .s_arvalid(s_arvalid),
        .s_arready(s_arready),
        .s_rdata  (s_rdata),
        .s_rresp  (s_rresp),
        .s_rvalid (s_rvalid),
        .s_rready (s_rready)
    );

    //========================================================================
    // BRAM 从机（index 0）
    //========================================================================
    rv_axi_lite_bram_slv #(
        .ADDR_W (14)
    ) u_bram_slv (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (s_awaddr[31:0]),
        .awvalid (s_awvalid[0]),
        .awready (bram_awready),
        .wdata   (s_wdata[31:0]),
        .wstrb   (s_wstrb[3:0]),
        .wvalid  (s_wvalid[0]),
        .wready  (bram_wready),
        .bresp   (),
        .bvalid  (bram_bvalid),
        .bready  (s_bready[0]),
        .araddr  (s_araddr[31:0]),
        .arvalid (s_arvalid[0]),
        .arready (bram_arready),
        .rdata   (bram_slv_rdata),
        .rresp   (),
        .rvalid  (bram_rvalid),
        .rready  (s_rready[0]),
        .b_addr  (bram_b_addr),
        .b_en    (bram_b_en),
        .b_we    (bram_b_we),
        .b_be    (bram_b_be),
        .b_wdata (bram_b_wdata),
        .b_rdata (bram_b_rdata)
    );

    //========================================================================
    // UART（index 1）
    //========================================================================
    rv_uart #(
        .DIV_DEFAULT (16'd434)
    ) u_uart (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (s_awaddr[63:32]),
        .awvalid (s_awvalid[1]),
        .awready (uart_awready),
        .wdata   (s_wdata[63:32]),
        .wstrb   (s_wstrb[7:4]),
        .wvalid  (s_wvalid[1]),
        .wready  (uart_wready),
        .bresp   (uart_bresp),
        .bvalid  (uart_bvalid),
        .bready  (s_bready[1]),
        .araddr  (s_araddr[63:32]),
        .arvalid (s_arvalid[1]),
        .arready (uart_arready),
        .rdata   (uart_rdata),
        .rresp   (uart_rresp),
        .rvalid  (uart_rvalid),
        .rready  (s_rready[1]),
        .uart_rx (uart_rx),
        .uart_tx (uart_tx),
        .irq     (uart_irq)
    );

    //========================================================================
    // GPIO（index 2）
    //========================================================================
    rv_gpio u_gpio (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (s_awaddr[95:64]),
        .awvalid (s_awvalid[2]),
        .awready (gpio_awready),
        .wdata   (s_wdata[95:64]),
        .wstrb   (s_wstrb[11:8]),
        .wvalid  (s_wvalid[2]),
        .wready  (gpio_wready),
        .bresp   (gpio_bresp),
        .bvalid  (gpio_bvalid),
        .bready  (s_bready[2]),
        .araddr  (s_araddr[95:64]),
        .arvalid (s_arvalid[2]),
        .arready (gpio_arready),
        .rdata   (gpio_rdata),
        .rresp   (gpio_rresp),
        .rvalid  (gpio_rvalid),
        .rready  (s_rready[2]),
        .key     (key),
        .led     (led),
        .irq_edge (evt_gpio_edge)
    );

    //========================================================================
    // CLINT（index 3）
    //========================================================================
    rv_clint u_clint (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (s_awaddr[127:96]),
        .awvalid (s_awvalid[3]),
        .awready (clint_awready),
        .wdata   (s_wdata[127:96]),
        .wstrb   (s_wstrb[15:12]),
        .wvalid  (s_wvalid[3]),
        .wready  (clint_wready),
        .bresp   (clint_bresp),
        .bvalid  (clint_bvalid),
        .bready  (s_bready[3]),
        .araddr  (s_araddr[127:96]),
        .arvalid (s_arvalid[3]),
        .arready (clint_arready),
        .rdata   (clint_rdata),
        .rresp   (clint_rresp),
        .rvalid  (clint_rvalid),
        .rready  (s_rready[3]),
        .irq     (clint_irq)
    );

    //========================================================================
    // P9: IRQ 聚合器（index 7，0xF020_0000 页）
    //   五源脉冲锁存 -> PENDING/ENABLE -> 单线 irq_ext；CLINT timer 不经过这里
    //========================================================================
    rv_irq_agg #(
        .N_SRC (8)
    ) u_irq_agg (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (s_awaddr[255:224]),
        .awvalid (s_awvalid[7]),
        .awready (agg_awready),
        .wdata   (s_wdata[255:224]),
        .wstrb   (s_wstrb[31:28]),
        .wvalid  (s_wvalid[7]),
        .wready  (agg_wready),
        .bresp   (agg_bresp),
        .bvalid  (agg_bvalid),
        .bready  (s_bready[7]),
        .araddr  (s_araddr[255:224]),
        .arvalid (s_arvalid[7]),
        .arready (agg_arready),
        .rdata   (agg_rdata),
        .rresp   (agg_rresp),
        .rvalid  (agg_rvalid),
        .rready  (s_rready[7]),
        .evt     (irq_evt_bus),
        .irq_out (agg_irq)
    );

    //========================================================================
    // DDR 从机（index 4，DDR_EN=1 时接入）
    //========================================================================
    rv_ddr_slv u_ddr_slv (
        .clk       (clk),
        .rst_n     (rst_n),
        .s_awaddr  (s_awaddr[159:128]),
        .s_awvalid (s_awvalid[4]),
        .s_awready (ddr_awready),
        .s_wdata   (s_wdata[159:128]),
        .s_wstrb   (s_wstrb[19:16]),
        .s_wvalid  (s_wvalid[4]),
        .s_wready  (ddr_wready),
        .s_bresp   (ddr_bresp),
        .s_bvalid  (ddr_bvalid),
        .s_bready  (s_bready[4]),
        .s_araddr  (s_araddr[159:128]),
        .s_arvalid (s_arvalid[4]),
        .s_arready (ddr_arready),
        .s_rdata   (ddr_rdata),
        .s_rresp   (ddr_rresp),
        .s_rvalid  (ddr_rvalid),
        .s_rready  (s_rready[4]),
        .m_awaddr  (da_awaddr),
        .m_awvalid (da_awvalid),
        .m_awready (da_awready),
        .m_wdata   (da_wdata),
        .m_wstrb   (da_wstrb),
        .m_wvalid  (da_wvalid),
        .m_wready  (da_wready),
        .m_bresp   (da_bresp),
        .m_bvalid  (da_bvalid),
        .m_bready  (da_bready),
        .m_araddr  (da_araddr),
        .m_arvalid (da_arvalid),
        .m_arready (da_arready),
        .m_rdata   (da_rdata),
        .m_rresp   (da_rresp),
        .m_rvalid  (da_rvalid),
        .m_rready  (da_rready),
        .dbg_cnts  (ddr_cnts),
        .dbg_araddr (ddr_araddr)
    );

    //========================================================================
    // P5: DDR 通路仲裁器（owner A = ddr_slv / owner D = dma -> 共享单拍 HP0 口）
    //========================================================================
    rv_ddr_arb #(
        .FIFO_DEPTH (8)
    ) u_ddr_arb (
        .clk        (clk),
        .rst_n      (rst_n),
        .a_awaddr    (da_awaddr),
        .a_awvalid   (da_awvalid),
        .a_awready   (da_awready),
        .a_wdata     (da_wdata),
        .a_wstrb     (da_wstrb),
        .a_wvalid    (da_wvalid),
        .a_wready    (da_wready),
        .a_bresp     (da_bresp),
        .a_bvalid    (da_bvalid),
        .a_bready    (da_bready),
        .a_araddr    (da_araddr),
        .a_arvalid   (da_arvalid),
        .a_arready   (da_arready),
        .a_rdata     (da_rdata),
        .a_rresp     (da_rresp),
        .a_rvalid    (da_rvalid),
        .a_rready    (da_rready),
        .d_awaddr    (dm_awaddr),
        .d_awvalid   (dm_awvalid),
        .d_awready   (dm_awready),
        .d_wdata     (dm_wdata),
        .d_wstrb     (dm_wstrb),
        .d_wvalid    (dm_wvalid),
        .d_wready    (dm_wready),
        .d_bresp     (dm_bresp),
        .d_bvalid    (dm_bvalid),
        .d_bready    (dm_bready),
        .d_araddr    (dm_araddr),
        .d_arvalid   (dm_arvalid),
        .d_arready   (dm_arready),
        .d_rdata     (dm_rdata),
        .d_rresp     (dm_rresp),
        .d_rvalid    (dm_rvalid),
        .d_rready    (dm_rready),
        .sh_awaddr   (m_ddr_awaddr),
        .sh_awvalid  (m_ddr_awvalid),
        .sh_awready  (m_ddr_awready),
        .sh_wdata    (m_ddr_wdata),
        .sh_wstrb    (m_ddr_wstrb),
        .sh_wvalid   (m_ddr_wvalid),
        .sh_wready   (m_ddr_wready),
        .sh_bresp    (m_ddr_bresp),
        .sh_bvalid   (m_ddr_bvalid),
        .sh_bready   (m_ddr_bready),
        .sh_araddr   (m_ddr_araddr),
        .sh_arvalid  (m_ddr_arvalid),
        .sh_arready  (m_ddr_arready),
        .sh_rdata    (m_ddr_rdata),
        .sh_rresp    (m_ddr_rresp),
        .sh_rvalid   (m_ddr_rvalid),
        .sh_rready   (m_ddr_rready)
    );

    //========================================================================
    // P5: DMA 引擎（寄存器窗口由 cache FSM 在 d_* 层截取；
    //     reg_req = d_req && 窗口命中，无独立握手——SoC 侧已代 ack）
    //========================================================================
    rv_dma #(
        .DDR_EN (DDR_EN),
        .RD_CAP (4),
        .WR_CAP (2)
    ) u_dma (
        .clk        (clk),
        .rst_n      (rst_n),
        .reg_req    (d_req && dma_win_hit),
        .reg_we     (d_we),
        .reg_off    (d_addr[7:0]),
        .reg_wdata  (d_wdata),
        .reg_be     (d_be),
        .reg_rdata  (dma_reg_rdata),
        .d_awaddr    (dm_awaddr),
        .d_awvalid   (dm_awvalid),
        .d_awready   (dm_awready),
        .d_wdata     (dm_wdata),
        .d_wstrb     (dm_wstrb),
        .d_wvalid    (dm_wvalid),
        .d_wready    (dm_wready),
        .d_bresp     (dm_bresp),
        .d_bvalid    (dm_bvalid),
        .d_bready    (dm_bready),
        .d_araddr    (dm_araddr),
        .d_arvalid   (dm_arvalid),
        .d_arready   (dm_arready),
        .d_rdata     (dm_rdata),
        .d_rresp     (dm_rresp),
        .d_rvalid    (dm_rvalid),
        .d_rready    (dm_rready),
        .b_addr     (dma_b_addr),
        .b_req      (dma_b_req),
        .b_we       (dma_b_we),
        .b_wdata    (dma_b_wdata),
        .b_launch   (dma_b_launch),
        .b_rvalid   (dma_b_rvalid),
        .b_rdata    (dma_b_rdata),
        .busy       (),
        .irq_pulse  (evt_dma)
    );

    //========================================================================
    // P6: CNN 加速器（寄存器窗口由 cache FSM 在 d_* 层截取；
    //     reg_req = d_req && 窗口命中，无独立握手——SoC 侧已代 ack）
    //=========================================================================
    rv_cnn u_cnn (
        .clk        (clk),
        .rst_n      (rst_n),
        .reg_req    (d_req && cnn_win_hit),
        .reg_we     (d_we),
        .reg_off    (d_addr[7:0]),
        .reg_wdata  (d_wdata),
        .reg_be     (d_be),
        .reg_rdata  (cnn_reg_rdata)
    );

    //========================================================================
    // 未映射（index 5）+ 仿真退出 + JTAG 调试字节口
    //========================================================================
    wire       dbg_wr_en;
    wire [7:0] dbg_wr_data;
    wire [10:0] dbg_wr_ptr;
    wire       dbg_prof_en;

    rv_axi_lite_misc_slv #(
        .SIM_EXIT_EN (SIM_EXIT_EN)
    ) u_misc_slv (
        .clk         (clk),
        .rst_n       (rst_n),
        .awaddr      (s_awaddr[191:160]),
        .awvalid     (s_awvalid[5]),
        .awready     (misc_awready),
        .wdata       (s_wdata[191:160]),
        .wstrb       (s_wstrb[23:20]),
        .wvalid      (s_wvalid[5]),
        .wready      (misc_wready),
        .bresp       (misc_bresp),
        .bvalid      (misc_bvalid),
        .bready      (s_bready[5]),
        .araddr      (s_araddr[191:160]),
        .arvalid     (s_arvalid[5]),
        .arready     (misc_arready),
        .rdata       (misc_rdata),
        .rresp       (misc_rresp),
        .rvalid      (misc_rvalid),
        .rready      (s_rready[5]),
        .sim_exit    (sim_exit),
        .sim_code    (sim_code),
        .sim_fail_id (sim_fail_id),
        .dbg_wr_en   (dbg_wr_en),
        .dbg_wr_data (dbg_wr_data),
        .prof_en     (dbg_prof_en),
        .soc_rst_req (soc_rst_req),
        .ddr_stat    (ddr_stat),
        .ddr_stat2   (ddr_araddr),
        .perf0       (cnt_mcycle),
        .perf1       (cnt_minstret),
        .perf2       (cnt_ddr_acc),
        .perf3       (cnt_ddr_wait),
        .perf4       (cnt_branch),
        .perf5       (cnt_ddr_rd),
        .perf6       (cnt_ddr_wr),
        .perf7       (dc_hit),
        .perf8       (dc_miss)
    );

    //========================================================================
    // GP0 mailbox（index 6）：PS<->PL 控制面
    //   内核侧走 demux（0xF010_0000 页）；GP0 侧为顶层 gp0_* 从口
    //========================================================================
    rv_gp0_mailbox u_gp0_mailbox (
        .clk     (clk),
        .rst_n   (rst_n),
        // 内核侧（demux slice 6）
        .s_awaddr  (s_awaddr[223:192]),
        .s_awvalid (s_awvalid[6]),
        .s_awready (mb_awready),
        .s_wdata   (s_wdata[223:192]),
        .s_wstrb   (s_wstrb[27:24]),
        .s_wvalid  (s_wvalid[6]),
        .s_wready  (mb_wready),
        .s_bresp   (mb_bresp),
        .s_bvalid  (mb_bvalid),
        .s_bready  (s_bready[6]),
        .s_araddr  (s_araddr[223:192]),
        .s_arvalid (s_arvalid[6]),
        .s_arready (mb_arready),
        .s_rdata   (mb_rdata),
        .s_rresp   (mb_rresp),
        .s_rvalid  (mb_rvalid),
        .s_rready  (s_rready[6]),
        // GP0 侧（顶层端口 -> axi_protocol_converter MI=AXI4LITE）
        .g_awaddr  (gp0_awaddr),
        .g_awvalid (gp0_awvalid),
        .g_awready (gp0_awready),
        .g_wdata   (gp0_wdata),
        .g_wstrb   (gp0_wstrb),
        .g_wvalid  (gp0_wvalid),
        .g_wready  (gp0_wready),
        .g_bresp   (gp0_bresp),
        .g_bvalid  (gp0_bvalid),
        .g_bready  (gp0_bready),
        .g_araddr  (gp0_araddr),
        .g_arvalid (gp0_arvalid),
        .g_arready (gp0_arready),
        .g_rdata   (gp0_rdata),
        .g_rresp   (gp0_rresp),
        .g_rvalid  (gp0_rvalid),
        .g_rready  (gp0_rready),
        // P9: PS 侧消息发布事件（GP0 属主写 PS_SEQ_W 拍）
        .evt_pulse (evt_mb)
    );

    //========================================================================
    // JTAG 逻辑串口（BSCANE2 USER1）
    //   无串口时可把 printf 输出经 JTAG 线取出，见 rv_jtag_dbg.v
    //========================================================================
    rv_jtag_dbg u_jtag_dbg (
        .clk      (clk),
        .rst_n    (rst_n),
        .wr_en    (dbg_wr_en),
        .wr_data  (dbg_wr_data),
        .wr_ptr   (dbg_wr_ptr)
    );

    //========================================================================
    // BRAM
    //========================================================================
    //========================================================================
    // P5: BRAM 端口 B 双用户 mux（slv 严格优先零延迟直通 / DMA 空闲拍服务）
    //========================================================================
    rv_bram_port_mux u_bram_mux (
        .clk     (clk),
        .rst_n   (rst_n),
        .s_en    (bram_b_en),
        .s_addr  (bram_b_addr),
        .s_we    (bram_b_we),
        .s_be    (bram_b_be),
        .s_wdata (bram_b_wdata),
        .d_req   (dma_b_req),
        .d_we    (dma_b_we),
        .d_addr  (dma_b_addr),
        .d_wdata (dma_b_wdata),
        .d_launch(dma_b_launch),
        .d_rvalid(dma_b_rvalid),
        .d_rdata (dma_b_rdata),
        .p_addr  (mx_p_addr),
        .p_en    (mx_p_en),
        .p_we    (mx_p_we),
        .p_be    (mx_p_be),
        .p_wdata (mx_p_wdata),
        .p_rdata (bram_b_rdata)
    );

    rv_bram_dp #(
        .WORDS (16384),
        .AW    (14)
    ) u_bram (
        .clk     (clk),
        .a_addr  (imem_addr[15:2]),
        .a_en    (1'b1),
        .a_rdata (imem_rdata),
        .b_addr  (mx_p_addr),
        .b_en    (mx_p_en),
        .b_we    (mx_p_we),
        .b_be    (mx_p_be),
        .b_wdata (mx_p_wdata),
        .b_rdata (bram_b_rdata)
    );

endmodule