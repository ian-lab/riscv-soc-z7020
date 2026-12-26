//============================================================================
// rv_gpio.v - 4 路 LED 输出 + 4 路按键输入
//
// 寄存器（字地址）：
//   0x0  RW: LED 输出（低 4 位有效，高电平点亮）
//   0x4  R : 按键输入（低 4 位，上拉，按下为 0）
//============================================================================
module rv_gpio (
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] awaddr,
    input  wire        awvalid,
    output wire        awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wvalid,
    output wire        wready,
    output wire [1:0]  bresp,
    output wire        bvalid,
    input  wire        bready,
    input  wire [31:0] araddr,
    input  wire        arvalid,
    output wire        arready,
    output wire [31:0] rdata,
    output wire [1:0]  rresp,
    output wire        rvalid,
    input  wire        rready,

    input  wire [3:0]  key,
    output wire [3:0]  led,
    // P9: 按键任意变化边沿脉冲（两级同步后检测，供 rv_irq_agg src4）
    output wire        irq_edge
);

    wire        wr_pulse, rd_pulse;
    wire [1:0]  wr_idx, rd_idx;
    wire [31:0] wr_data;
    wire [3:0]  wr_be;

    reg  [31:0] led_q;
    reg  [31:0] rd_mux;

    assign led = led_q[3:0];

    always @(*) begin
        case (rd_idx)
            2'd0:    rd_mux = led_q;
            2'd1:    rd_mux = {28'd0, key};
            default: rd_mux = 32'd0;
        endcase
    end

    rv_axi_lite_csr_slv u_csr (
        .clk      (clk),
        .rst_n    (rst_n),
        .awaddr   (awaddr),
        .awvalid  (awvalid),
        .awready  (awready),
        .wdata    (wdata),
        .wstrb    (wstrb),
        .wvalid   (wvalid),
        .wready   (wready),
        .bresp    (bresp),
        .bvalid   (bvalid),
        .bready   (bready),
        .araddr   (araddr),
        .arvalid  (arvalid),
        .arready  (arready),
        .rdata    (rdata),
        .rresp    (rresp),
        .rvalid   (rvalid),
        .rready   (rready),
        .wr_pulse (wr_pulse),
        .wr_idx   (wr_idx),
        .wr_data  (wr_data),
        .wr_be    (wr_be),
        .rd_idx   (rd_idx),
        .rd_pulse (rd_pulse),
        .rd_data  (rd_mux)
    );

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            led_q <= 32'd0;
        end else if (wr_pulse && wr_idx == 2'd0) begin
            led_q <= wr_data;
        end
    end

    //------------------------------------------------------------------
    // P9: key 两级同步 + 任意变化边沿脉冲
    //   复位值取上拉空闲电平 4'hF，避免复位释放假脉冲；读路径保持
    //   原 raw key（零回归风险），同步器仅供边沿检测。
    //------------------------------------------------------------------
    reg  [3:0] key_sync1, key_sync2, key_prev;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            key_sync1 <= 4'hF;
            key_sync2 <= 4'hF;
            key_prev  <= 4'hF;
        end else begin
            key_sync1 <= key;
            key_sync2 <= key_sync1;
            key_prev  <= key_sync2;
        end
    end

    assign irq_edge = |(key_sync2 ^ key_prev);

endmodule
