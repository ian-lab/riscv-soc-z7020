//============================================================================
// rv_bram_dp.v - 64 KB 真双端口 BRAM
//
//   端口 A：取指（只读，输出寄存，固定 1 拍延迟）
//   端口 B：数据（AXI4-Lite 从机驱动，支持字节使能写）
//
// 综合时由 Vivado 推断为 RAMB36 真双端口。初始化由 testbench 通过
// $readmemh 直接写入，上板时改用 Vivado 的 BRAM 初始化（P5 处理）。
//============================================================================
module rv_bram_dp #(
    parameter WORDS = 16384,           // 16K x 32b = 64 KB
    parameter AW    = 14
)(
    input  wire              clk,

    // ---------------- 端口 A：取指 ----------------
    input  wire [AW-1:0]     a_addr,
    input  wire              a_en,
    output reg  [31:0]       a_rdata,

    // ---------------- 端口 B：数据 ----------------
    input  wire [AW-1:0]     b_addr,
    input  wire              b_en,
    input  wire              b_we,
    input  wire [3:0]        b_be,
    input  wire [31:0]       b_wdata,
    output reg  [31:0]       b_rdata
);

    reg [31:0] mem [0:WORDS-1];

    // 程序预载：Vivado 依据该 initial 块把内容写进 RAMB 的 INIT 属性，
    // 因此比特流上电即带程序，无需外部加载。
    //
    // 路径策略（A2 踩坑总结）：
    //   module_ref 的 OOC 综合工作目录是 a2_bd.runs/<ip>_synth_1/，相对路径
    //   "prog.hex" 在那里找不到文件，Synth 8-4445 只告警不报错，BRAM 静默全零，
    //   CPU 复位取指 0x00000000（非法指令）卡死。故综合时改用绝对路径，
    //   仿真时仍用相对路径（由 testbench 目录提供）。
    initial begin
`ifdef SYNTHESIS
        $readmemh("<WORKSPACE>/a3_sw/irq_demo_brd.hex", mem);
`else
        $readmemh("prog.hex", mem);
`endif
    end

    always @(posedge clk) begin
        if (a_en) a_rdata <= mem[a_addr];

        if (b_en && b_we) begin
            if (b_be[0]) mem[b_addr][7:0]   <= b_wdata[7:0];
            if (b_be[1]) mem[b_addr][15:8]  <= b_wdata[15:8];
            if (b_be[2]) mem[b_addr][23:16] <= b_wdata[23:16];
            if (b_be[3]) mem[b_addr][31:24] <= b_wdata[31:24];
        end

        if (b_en && !b_we) begin
            b_rdata <= mem[b_addr];
        end
    end

endmodule
