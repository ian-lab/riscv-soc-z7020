//============================================================================
// rv_regfile.v - 32x32 通用寄存器堆
// 两个组合读口，一个同步写口；x0 恒为 0
//============================================================================
module rv_regfile (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        we,
    input  wire [4:0]  waddr,
    input  wire [31:0] wdata,
    input  wire [4:0]  raddr1,
    output wire [31:0] rdata1,
    input  wire [4:0]  raddr2,
    output wire [31:0] rdata2
);

    reg [31:0] rf [0:31];
    integer i;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (i = 0; i < 32; i = i + 1) rf[i] <= 32'd0;
        end else if (we && (waddr != 5'd0)) begin
            rf[waddr] <= wdata;
        end
    end

    // 写后读穿透：同周期写同一地址时，读口返回新值
    assign rdata1 = (raddr1 == 5'd0) ? 32'd0 :
                    ((we && (waddr == raddr1)) ? wdata : rf[raddr1]);
    assign rdata2 = (raddr2 == 5'd0) ? 32'd0 :
                    ((we && (waddr == raddr2)) ? wdata : rf[raddr2]);

endmodule
