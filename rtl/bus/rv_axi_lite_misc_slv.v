//============================================================================
// rv_axi_lite_misc_slv.v - 未映射地址、仿真退出口、JTAG 调试字节口
//
// 行为：
//   * 写 0xF000_0000：置 sim_exit 脉冲，sim_code = wdata（1=通过，0=失败）
//   * 写 0xF000_0004：记录失败用例编号
//   * 写 0xF000_0010：把 wdata[7:0] 送到 JTAG 调试通道（BSCANE2），返回 OKAY
//   * 写 0xF000_0008：板级软复位（bit0=1 产生单拍 soc_rst_req），与 profiling 解耦
//   * 写 0xF000_002C：性能剖析窗口开关（1=开 0=关），供 testbench 统计 IPC
//   * 读：返回 0
//   * 其它地址：返回 DECERR
//
// SIM_EXIT_EN=0 时 0xF000_0000/4 退化为错误从机（上板版本），
// 但调试字节口始终有效。
//============================================================================
module rv_axi_lite_misc_slv #(
    parameter SIM_EXIT_EN = 1
)(
    input  wire          clk,
    input  wire          rst_n,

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

    output reg           sim_exit,
    output reg  [31:0]   sim_code,
    output reg  [31:0]   sim_fail_id,

    output reg           dbg_wr_en,       // 单拍脉冲
    output reg  [7:0]    dbg_wr_data,

    output reg           prof_en,          // 性能剖析窗口（供 testbench 计数）

    // 板级软复位请求：写 0xF000_0008 bit0=1 产生单拍脉冲，
    // a2_top 用它把 SoC 拉回复位（DDR 预填完成后再放行 SoC 开跑）。
    // 仿真环境可忽略（悬空即可）。
    output wire          soc_rst_req,

    // 调试观测寄存器（只读，0xF000_0020）
    input  wire [31:0]   ddr_stat,
    input  wire [31:0]   ddr_stat2,

    // 性能计数器（只读，0xF000_0030..0x0050）
    input  wire [31:0]   perf0,   // mcycle 低 32 位
    input  wire [31:0]   perf1,   // minstret（退休指令数）
    input  wire [31:0]   perf2,   // DDR 数据访问次数
    input  wire [31:0]   perf3,   // DDR 数据等待周期数
    input  wire [31:0]   perf4,   // 已提交分支指令数
    input  wire [31:0]   perf5,   // DDR 读次数
    input  wire [31:0]   perf6,   // DDR 写次数
    input  wire [31:0]   perf7,   // D-cache 命中
    input  wire [31:0]   perf8    // D-cache 缺失
);

    localparam [31:0] A_DBG  = 32'hF000_0010;
    localparam [31:0] A_PROF = 32'hF000_0008;
    localparam [31:0] A_PROF2 = 32'hF000_002C;   // profiling 窗口（与软复位分离）
    localparam [31:0] A_STAT = 32'hF000_0020;
    localparam [31:0] A_ST2  = 32'hF000_0024;
    localparam [31:0] A_P0   = 32'hF000_0030;
    localparam [31:0] A_P1   = 32'hF000_0034;
    localparam [31:0] A_P2   = 32'hF000_0038;
    localparam [31:0] A_P3   = 32'hF000_003C;
    localparam [31:0] A_P4   = 32'hF000_0040;
    localparam [31:0] A_P5   = 32'hF000_0044;
    localparam [31:0] A_P6   = 32'hF000_0048;
    localparam [31:0] A_P7   = 32'hF000_004C;
    localparam [31:0] A_P8   = 32'hF000_0050;

    localparam [2:0] S_IDLE = 3'd0,
                     S_WR   = 3'd1,
                     S_WB   = 3'd2,
                     S_RR   = 3'd3;

    reg [2:0]  st;
    reg [31:0] addr_q;
    reg        hit_exit, hit_fail, hit_dbg, hit_prof, hit_prof2;
    reg        soc_rst_q;                 // 软复位请求锁存（单拍脉冲源）

    // 软复位请求输出：单拍脉冲（写 A_PROF bit0=1 后置起，下一拍自动清零）
    assign soc_rst_req = soc_rst_q;

    assign awready = (st == S_IDLE);
    assign arready = (st == S_IDLE);
    assign wready  = (st == S_WR);
    assign bvalid  = (st == S_WB);
    assign rvalid  = (st == S_RR);
    assign rdata   = (addr_q == A_STAT) ? ddr_stat  :
                     (addr_q == A_ST2)  ? ddr_stat2 :
                     (addr_q == A_P0)   ? perf0     :
                     (addr_q == A_P1)   ? perf1     :
                     (addr_q == A_P2)   ? perf2     :
                     (addr_q == A_P3)   ? perf3     :
                     (addr_q == A_P4)   ? perf4     :
                     (addr_q == A_P5)   ? perf5     :
                     (addr_q == A_P6)   ? perf6     :
                     (addr_q == A_P7)   ? perf7     :
                     (addr_q == A_P8)   ? perf8     : 32'd0;

    // 未映射地址一律 DECERR；四个已识别的写口返回 OKAY
    assign bresp = (hit_exit || hit_fail || hit_dbg || hit_prof || hit_prof2) ? 2'b00 : 2'b11;

    // rresp 必须与 st 同步：demux 在 rvalid 拉高的同一拍按 ar_sel 把各从机的
    // rresp 选通到主口。若 rresp 是纯组合（依赖 hit_* 寄存器），会晚一拍翻转，
    // 出现「rvalid=1 但 rresp=00」的窗口，违反 AXI 响应期间信号稳定的要求
    // （axi_lite_checker p_r_hold 断言会抓到）。ddr_path_test 读 0x4000_0000
    // （DDR_EN=0 时走 misc 返回 DECERR）实测触发过该违例。
    assign rresp = (st == S_RR) ?
                   (((addr_q == A_STAT) || (addr_q == A_ST2)
                     || (addr_q == A_P0) || (addr_q == A_P1) || (addr_q == A_P2)
                     || (addr_q == A_P3) || (addr_q == A_P4) || (addr_q == A_P5)
                     || (addr_q == A_P6) || (addr_q == A_P7)
                     || (addr_q == A_P8)) ? 2'b00 : 2'b11) : 2'b00;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st          <= S_IDLE;
            addr_q      <= 32'd0;
            hit_exit    <= 1'b0;
            hit_fail    <= 1'b0;
            hit_dbg     <= 1'b0;
            hit_prof    <= 1'b0;
            hit_prof2   <= 1'b0;
            sim_exit    <= 1'b0;
            sim_code    <= 32'd0;
            sim_fail_id <= 32'd0;
            dbg_wr_en   <= 1'b0;
            dbg_wr_data <= 8'd0;
            prof_en     <= 1'b0;
            soc_rst_q   <= 1'b0;
        end else begin
            sim_exit  <= 1'b0;
            dbg_wr_en <= 1'b0;
            soc_rst_q <= 1'b0;            // 单拍脉冲：非置位拍自动清零

            case (st)
                S_IDLE: begin
                    if (awvalid) begin
                        addr_q   <= awaddr;
                        hit_exit <= SIM_EXIT_EN && (awaddr == 32'hF000_0000);
                        hit_fail <= SIM_EXIT_EN && (awaddr == 32'hF000_0004);
                        hit_dbg  <= (awaddr == A_DBG);
                        hit_prof <= (awaddr == A_PROF);
                        hit_prof2<= (awaddr == A_PROF2);
                        st       <= S_WR;
                    end else if (arvalid) begin
                        addr_q   <= araddr;
                        hit_exit <= 1'b0;
                        hit_fail <= 1'b0;
                        hit_dbg  <= 1'b0;
                        hit_prof <= 1'b0;
                        hit_prof2<= 1'b0;
                        st       <= S_RR;
                    end
                end

                S_WR: begin
                    if (wvalid) begin
                        if (hit_exit) begin
                            sim_exit <= 1'b1;
                            sim_code <= wdata;
                        end else if (hit_fail) begin
                            sim_fail_id <= wdata;
                        end else if (hit_dbg) begin
                            dbg_wr_en   <= 1'b1;
                            dbg_wr_data <= wdata[7:0];
                        end else if (hit_prof) begin
                            // 板级软复位：bit0=1 时产生单拍 soc_rst_req 脉冲
                            // （下一拍自动清零，a2_top 边沿检测捕获）
                            if (wdata[0]) soc_rst_q <= 1'b1;
                        end else if (hit_prof2) begin
                            // profiling 窗口独立寄存器，业务代码误写也不会复位 SoC
                            prof_en <= wdata[0];
                        end
                        st <= S_WB;
                    end
                end

                S_WB: if (bready) st <= S_IDLE;
                S_RR: if (rready) st <= S_IDLE;

                default: st <= S_IDLE;
            endcase
        end
    end

endmodule
