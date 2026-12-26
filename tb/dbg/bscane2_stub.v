//============================================================================
// bscane2_stub.v - BSCANE2 的仿真替身（仅 VCS 用，综合时用 Xilinx 真原语）
//
// VCS 里没有 Xilinx 器件的原语模型，例化 BSCANE2 会报 unresolved module。
// 这里给一个空模型：所有输出恒定，RESET 常有效，使调试通道在仿真中保持静止。
// 仿真中的 printf 走真实 UART 通路，JTAG 通道不参与。
//============================================================================
module BSCANE2 #(
    parameter integer JTAG_CHAIN = 1
)(
    output wire CAPTURE,
    output wire DRCK,
    output wire RESET,
    output wire RUNTEST,
    output wire SEL,
    output wire SHIFT,
    output wire TCK,
    output wire TDI,
    input  wire TDO,
    output wire UPDATE
);

    assign CAPTURE = 1'b0;
    assign DRCK    = 1'b0;
    assign RESET   = 1'b1;      // 常复位，调试通道保持安静
    assign RUNTEST = 1'b0;
    assign SEL     = 1'b0;
    assign SHIFT   = 1'b0;
    assign TCK     = 1'b0;
    assign TDI     = 1'b0;
    assign UPDATE  = 1'b0;

endmodule
