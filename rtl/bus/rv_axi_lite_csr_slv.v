//============================================================================
// rv_axi_lite_csr_slv.v - 4 字寄存器块的通用 AXI4-Lite 从机骨架
//
// 只负责 AXI 握手与地址锁存，寄存器语义由外设实现：
//   * 写：产生 1 拍 wr_pulse，附带索引/数据/字节使能
//   * 读：rd_idx 在响应期间保持，外设据此组合给出 rd_data
//   * rd_pulse 在读握手完成的当拍有效（用于读清/弹出等副作用）
//============================================================================
module rv_axi_lite_csr_slv (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- AXI4-Lite 从口 ----------------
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
    input  wire [31:0] rdata,
    output wire [1:0]  rresp,
    output wire        rvalid,
    input  wire        rready,

    // ---------------- 外设侧 ----------------
    output reg         wr_pulse,
    output reg  [1:0]  wr_idx,
    output reg  [31:0] wr_data,
    output reg  [3:0]  wr_be,
    output reg  [1:0]  rd_idx,
    output wire        rd_pulse,
    input  wire [31:0] rd_data
);

    localparam [2:0] S_IDLE = 3'd0,
                     S_WR   = 3'd1,
                     S_WB   = 3'd2,
                     S_RR   = 3'd3;

    reg [2:0]  st;

    assign awready = (st == S_IDLE);
    assign arready = (st == S_IDLE);
    assign wready  = (st == S_WR);
    assign bvalid  = (st == S_WB);
    assign bresp   = 2'b00;
    assign rvalid  = (st == S_RR);
    assign rresp   = 2'b00;
    assign rdata   = rd_data;          // 读数据直通，rd_idx 在响应期间保持

    assign rd_pulse = (st == S_RR) && rready;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st       <= S_IDLE;
            wr_pulse <= 1'b0;
            wr_idx   <= 2'd0;
            wr_data  <= 32'd0;
            wr_be    <= 4'd0;
            rd_idx   <= 2'd0;
        end else begin
            wr_pulse <= 1'b0;

            case (st)
                S_IDLE: begin
                    if (awvalid) begin
                        wr_idx <= awaddr[3:2];
                        st     <= S_WR;
                    end else if (arvalid) begin
                        rd_idx <= araddr[3:2];
                        st     <= S_RR;
                    end
                end

                S_WR: begin
                    if (wvalid) begin
                        wr_data  <= wdata;
                        wr_be    <= wstrb;
                        wr_pulse <= 1'b1;
                        st       <= S_WB;
                    end
                end

                S_WB: if (bready) st <= S_IDLE;
                S_RR: if (rready) st <= S_IDLE;

                default: st <= S_IDLE;
            endcase
        end
    end

endmodule
