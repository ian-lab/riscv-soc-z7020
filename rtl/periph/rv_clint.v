//============================================================================
// rv_clint.v - 机器模式定时器（mtime / mtimecmp）
//
// 寄存器（字地址）：
//   0x0  RW: mtime   低 32 位（只写有效，硬件自增）
//   0x4  RW: mtime   高 32 位
//   0x8  RW: mtimecmp 低 32 位
//   0xC  RW: mtimecmp 高 32 位
//
// irq 为电平输出：mtime >= mtimecmp 时持续有效，软件写新的 mtimecmp 才清除。
// 复位值 mtimecmp = 全 1，保证上电不误触发。
//============================================================================
module rv_clint (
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

    output wire        irq
);

    wire        wr_pulse, rd_pulse;
    wire [1:0]  wr_idx, rd_idx;
    wire [31:0] wr_data;
    wire [3:0]  wr_be;

    reg  [63:0] mtime;
    reg  [63:0] mtimecmp;
    reg  [31:0] rd_mux;

    always @(*) begin
        case (rd_idx)
            2'd0:    rd_mux = mtime[31:0];
            2'd1:    rd_mux = mtime[63:32];
            2'd2:    rd_mux = mtimecmp[31:0];
            default: rd_mux = mtimecmp[63:32];
        endcase
    end

    assign irq = (mtime >= mtimecmp);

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
            mtime    <= 64'd0;
            mtimecmp <= 64'hFFFF_FFFF_FFFF_FFFF;
        end else begin
            mtime <= mtime + 64'd1;

            if (wr_pulse) begin
                case (wr_idx)
                    2'd0: mtime[31:0]    <= wr_data;
                    2'd1: mtime[63:32]   <= wr_data;
                    2'd2: mtimecmp[31:0] <= wr_data;
                    2'd3: mtimecmp[63:32]<= wr_data;
                    default: ;
                endcase
            end
        end
    end

endmodule
