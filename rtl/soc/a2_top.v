//============================================================================
// a2_top.v - A2 板级顶层：SoC + DDR 数据通路（供 BD 包裹集成）
//
// 结构：
//   clk（K17 50 MHz，BD 外部端口）
//     -> MMCME2（1:1，50 MHz，无相移）-> clk_pl
//     -> riscv_soc（DDR_EN=1）
//   rst_n（E17 按键，异步）-> 两级同步 -> rst_n_s -> SoC
//
//   SoC 的 m_ddr_*（AXI4 full 单笔 burst；P5 起 SoC 内经 rv_ddr_arb 共享端口仲裁）
//   在 BD 内直连 PS S_AXI_HP0（无协议转换器）-> DDR
//
// 注：BD 包裹后本模块的 clk/rst_n 为 BD 外部端口，由 wrapper XDC 约束。
//============================================================================
module a2_top (
    input  wire       clk,
    input  wire       rst_n,

    output wire [3:0] led,
    input  wire [3:0] key,
    output wire       uart_tx,
    input  wire       uart_rx,

    // ---------------- GP0 mailbox 从口（PS M_AXI_GP0 -> axi_protocol_converter） --------
    // AXI4-Lite slave：PS 地址 0x4000_00xx；内核侧视图 0xF010_00xx（riscv_soc demux index 6）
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
    input  wire        gp0_rready,

    // ---------------- DDR 主口（BD 内直连 PS S_AXI_HP0，无协议转换器） ----------------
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
    output wire        m_ddr_rready
);

    //------------------------------------------------------------------------
    // 时钟：MMCME2 1:1（无相移），输出 clk_pl 供 SoC
    // 目的：把外部时钟纳入片内时钟树，BD 内时钟路径可分析
    //------------------------------------------------------------------------
    wire clk_pl;
    wire clk_fb;

    MMCME2_ADV #(
        .BANDWIDTH          ("OPTIMIZED"),
        .CLKFBOUT_MULT_F    (20.000),
        .CLKFBOUT_PHASE     (0.000),
        .CLKIN1_PERIOD      (20.000),
        .CLKOUT0_DIVIDE_F   (20.000),
        .CLKOUT0_PHASE      (0.000),
        .CLKOUT0_DUTY_CYCLE (0.500),
        .DIVCLK_DIVIDE      (1),
        .REF_JITTER1        (0.010)
    ) u_mmcm (
        .CLKIN1   (clk),
        .CLKIN2   (1'b0),
        .PWRDWN   (1'b0),
        .RST      (1'b0),
        .CLKFBOUT (clk_fb),
        .CLKFBIN  (clk_fb),
        .CLKOUT0  (clk_pl),
        .CLKOUT1  (),
        .CLKOUT2  (),
        .CLKOUT3  (),
        .CLKOUT4  (),
        .CLKOUT5  (),
        .LOCKED   (),
        .DRDY     (),
        .CLKINSTOPPED (),
        .CLKFBSTOPPED  ()
    );

    //------------------------------------------------------------------------
    // LED 反相（低电平点亮，与 fpga_top 一致）
    //------------------------------------------------------------------------
    wire [3:0] led_soc;
    assign led = ~led_soc;

    //------------------------------------------------------------------------
    // 复位同步（异步置位、同步释放）+ 板级软复位合并
    //
    // 软复位机制（任务 #41 竞态修复）：
    //   SoC 写 0xF000_0008 bit0=1 -> misc_slv 产生单拍 soc_rst_req 脉冲。
    //   本模块捕获该脉冲后把 SoC 拉回复置若干拍再释放。
    //
    // 用途：fpga -f 重烧后 SoC 立即从 BRAM 0 开跑 ddr_path_test，但此时
    //   DDR 尚未预填（xsdb/FSBL 还没写测试图案），导致步骤 1/2 读失败。
    //   验证流程改为：烧写后先让 SoC 空转在复位中 -> xsdb 预填 DDR ->
    //   xsdb 写 0xF000_0008 触发软复位放行 SoC -> SoC 开跑时 DDR 已就绪。
    //------------------------------------------------------------------------
    reg [1:0] rst_sync;

    always @(posedge clk_pl or negedge rst_n) begin
        if (!rst_n) rst_sync <= 2'b00;
        else        rst_sync <= {rst_sync[0], 1'b1};
    end

    wire rst_n_base = rst_sync[1];

    // 软复位脉冲捕获（clk_pl 域，misc_slv 同域，单信号无需同步器）
    reg         srst_d;
    reg [15:0]  srst_cnt;          // 保持 ~1.31 ms @ 50 MHz（65536 拍），足够 AXI 静默
    wire        srst_active = |srst_cnt;

    always @(posedge clk_pl or negedge rst_n) begin
        if (!rst_n) begin
            srst_d   <= 1'b0;
            srst_cnt <= 16'd0;
        end else begin
            srst_d <= soc_rst_req;
            if (soc_rst_req && !srst_d)
                srst_cnt <= 16'hFFFF;           // 上升沿：重新装填计数
            else if (srst_cnt != 16'd0)
                srst_cnt <= srst_cnt - 16'd1;   // 递减直到 0
        end
    end

    // SoC 复位 = 硬件复位 & 软复位保持期（任一有效即复位）
    wire rst_n_s = rst_n_base & ~srst_active;

    //------------------------------------------------------------------------
    // SoC（DDR 使能）
    //------------------------------------------------------------------------
    wire soc_rst_req;

    riscv_soc #(
        .RESET_PC    (32'h0000_0000),
        .SIM_EXIT_EN (1'b0),
        .DDR_EN      (1'b1)
    ) u_soc (
        .clk         (clk_pl),
        .rst_n       (rst_n_s),
        .led         (led_soc),
        .key         (key),
        .uart_tx     (uart_tx),
        .uart_rx     (uart_rx),
        .sim_exit    (),
        .sim_code    (),
        .sim_fail_id (),
        .soc_rst_req (soc_rst_req),
        .gp0_awaddr  (gp0_awaddr),
        .gp0_awvalid (gp0_awvalid),
        .gp0_awready (gp0_awready),
        .gp0_wdata   (gp0_wdata),
        .gp0_wstrb   (gp0_wstrb),
        .gp0_wvalid  (gp0_wvalid),
        .gp0_wready  (gp0_wready),
        .gp0_bresp   (gp0_bresp),
        .gp0_bvalid  (gp0_bvalid),
        .gp0_bready  (gp0_bready),
        .gp0_araddr  (gp0_araddr),
        .gp0_arvalid (gp0_arvalid),
        .gp0_arready (gp0_arready),
        .gp0_rdata   (gp0_rdata),
        .gp0_rresp   (gp0_rresp),
        .gp0_rvalid  (gp0_rvalid),
        .gp0_rready  (gp0_rready),
        .m_ddr_awaddr  (m_ddr_awaddr),
        .m_ddr_awvalid (m_ddr_awvalid),
        .m_ddr_awready (m_ddr_awready),
        .m_ddr_wdata   (m_ddr_wdata),
        .m_ddr_wstrb   (m_ddr_wstrb),
        .m_ddr_wvalid  (m_ddr_wvalid),
        .m_ddr_wready  (m_ddr_wready),
        .m_ddr_bresp   (m_ddr_bresp),
        .m_ddr_bvalid  (m_ddr_bvalid),
        .m_ddr_bready  (m_ddr_bready),
        .m_ddr_araddr  (m_ddr_araddr),
        .m_ddr_arvalid (m_ddr_arvalid),
        .m_ddr_arready (m_ddr_arready),
        .m_ddr_rdata   (m_ddr_rdata),
        .m_ddr_rresp   (m_ddr_rresp),
        .m_ddr_rvalid  (m_ddr_rvalid),
        .m_ddr_rready  (m_ddr_rready)
    );

endmodule