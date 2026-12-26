//============================================================================
// rv_axi_lite_bram_slv.v - 双端口 BRAM 的数据端口 AXI4-Lite 从机
//
// 时序：AW/AR 接受 -> 1 拍访存 -> 1 拍响应。
// 所有握手信号为组合输出，状态机只负责推进阶段，避免寄存握手带来的竞争。
// 写使能由 wvalid 门控，保证写入时数据已稳定。
//============================================================================
module rv_axi_lite_bram_slv #(
    parameter ADDR_W = 14              // 字数（14 -> 16K 字 = 64 KB）
)(
    input  wire          clk,
    input  wire          rst_n,

    // ---------------- AXI4-Lite 从口 ----------------
    input  wire [31:0]   awaddr,
    input  wire          awvalid,
    output wire          awready,
    input  wire [31:0]   wdata,
    input  wire [3:0]    wstrb,
    input  wire          wvalid,
    output wire          wready,
    output wire [1:0]    bresp,
    output wire          bvalid,
    input  wire          bready,
    input  wire [31:0]   araddr,
    input  wire          arvalid,
    output wire          arready,
    output wire [31:0]   rdata,
    output wire [1:0]    rresp,
    output wire          rvalid,
    input  wire          rready,

    // ---------------- BRAM 端口 B ----------------
    output wire [ADDR_W-1:0] b_addr,
    output wire              b_en,
    output wire              b_we,
    output wire [3:0]        b_be,
    output wire [31:0]       b_wdata,
    input  wire [31:0]       b_rdata
);

    localparam [2:0] S_IDLE = 3'd0,
                     S_WR   = 3'd1,
                     S_WB   = 3'd2,
                     S_RD   = 3'd3,
                     S_RR   = 3'd4;

    reg [2:0]  st;
    reg [31:0] addr_q;

    assign awready = (st == S_IDLE);
    assign arready = (st == S_IDLE);
    assign wready  = (st == S_WR);
    assign bvalid  = (st == S_WB);
    assign bresp   = 2'b00;                    // OKAY
    assign rvalid  = (st == S_RR);
    assign rresp   = 2'b00;                    // OKAY
    assign rdata   = b_rdata;

    assign b_addr  = addr_q[ADDR_W+1:2];
    assign b_we    = (st == S_WR);
    assign b_en    = (st == S_RD) || ((st == S_WR) && wvalid);
    assign b_be    = wstrb;
    assign b_wdata = wdata;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st     <= S_IDLE;
            addr_q <= 32'd0;
        end else begin
            case (st)
                S_IDLE: begin
                    if (awvalid) begin
                        addr_q <= awaddr;
                        st     <= S_WR;
                    end else if (arvalid) begin
                        addr_q <= araddr;
                        st     <= S_RD;
                    end
                end

                S_WR:  if (wvalid) st <= S_WB;
                S_WB:  if (bready) st <= S_IDLE;
                S_RD:  st <= S_RR;             // 本拍 b_en 有效
                S_RR:  if (rready) st <= S_IDLE;

                default: st <= S_IDLE;
            endcase
        end
    end

endmodule
