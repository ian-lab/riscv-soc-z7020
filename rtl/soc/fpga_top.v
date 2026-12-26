//============================================================================
// fpga_top.v - 板级顶层（纯 PL，无 DDR）
//
// 职责：
//   * 只暴露板卡上真实存在的信号，仿真专用端口在此悬空，
//     避免实现阶段出现"未约束 IO"
//   * 复位同步：按键为异步输入，经两级同步后作为系统复位
//   * DDR_EN=0：0x4000_0000 窗口无物理通路（纯 PL 工程不接 DDR）
//
// Zynq PS + DDR 版本见 a2_top.v（BD 包裹集成）。
//============================================================================
module fpga_top (
    input  wire       clk,
    input  wire       rst_n,

    output wire [3:0] led,
    input  wire [3:0] key,
    output wire       uart_tx,
    input  wire       uart_rx
);

    //------------------------------------------------------------------------
    // LED 电平平性：本板为「低电平点亮」
    //
    // 实测依据（bringup 校准阶段）：向 GPIO_LED 写 0xF 时四颗全灭、写 0x0 时
    // 四颗全亮；逐个写 1<<i 时对应那颗灭、其余亮。即 FPGA 引脚为高 → 灯灭。
    //
    // 原理图（MicroZUS 20170910）上四路为 PNP 接法：发射极接 LED 阴极、
    // 集电极接地、基极由 Bank35 引脚驱动，故基极拉低才导通点亮。
    // 厂商 demo 注释写 "1 - on" 与实物不符，以实测为准。
    //
    // 这里统一反相，使 RTL/软件侧保持「1 = 点亮」的直觉语义；
    // 板级电气差异只在这一层体现。
    //------------------------------------------------------------------------
    wire [3:0] led_soc;

    assign led = ~led_soc;

    //------------------------------------------------------------------------
    // 复位同步（异步置位、同步释放）
    //------------------------------------------------------------------------
    reg [1:0] rst_sync;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) rst_sync <= 2'b00;
        else        rst_sync <= {rst_sync[0], 1'b1};
    end

    wire rst_n_s = rst_sync[1];

    //------------------------------------------------------------------------
    // SoC（DDR 不使能：0x4000_0000 窗口悬空）
    //------------------------------------------------------------------------
    riscv_soc #(
        .RESET_PC    (32'h0000_0000),
        .SIM_EXIT_EN (1'b0),
        .DDR_EN      (1'b0)
    ) u_soc (
        .clk         (clk),
        .rst_n       (rst_n_s),
        .led         (led_soc),
        .key         (key),
        .uart_tx     (uart_tx),
        .uart_rx     (uart_rx),
        .sim_exit    (),
        .sim_code    (),
        .sim_fail_id (),
        // GP0 mailbox 悬空（无 PS GP0 源）：输入绑死防 X 传播
        .gp0_awaddr  (32'd0),
        .gp0_awvalid (1'b0),
        .gp0_awready (),
        .gp0_wdata   (32'd0),
        .gp0_wstrb   (4'd0),
        .gp0_wvalid  (1'b0),
        .gp0_wready  (),
        .gp0_bresp   (),
        .gp0_bvalid  (),
        .gp0_bready  (1'b0),
        .gp0_araddr  (32'd0),
        .gp0_arvalid (1'b0),
        .gp0_arready (),
        .gp0_rdata   (),
        .gp0_rresp   (),
        .gp0_rvalid  (),
        .gp0_rready  (1'b0),
        // DDR 主口悬空（DDR_EN=0，窗口无物理通路）
        .m_ddr_awaddr  (),
        .m_ddr_awvalid (),
        .m_ddr_awready (1'b0),
        .m_ddr_wdata   (),
        .m_ddr_wstrb   (),
        .m_ddr_wvalid  (),
        .m_ddr_wready  (1'b0),
        .m_ddr_bresp   (2'b00),
        .m_ddr_bvalid  (1'b0),
        .m_ddr_bready  (),
        .m_ddr_araddr  (),
        .m_ddr_arvalid (),
        .m_ddr_arready (1'b0),
        .m_ddr_rdata   (32'd0),
        .m_ddr_rresp   (2'b00),
        .m_ddr_rvalid  (1'b0),
        .m_ddr_rready  ()
    );

endmodule