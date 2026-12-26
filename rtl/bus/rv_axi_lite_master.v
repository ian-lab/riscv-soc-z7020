//============================================================================
// rv_axi_lite_master.v - 核侧 req/ack 握手 -> AXI4-Lite 主口
//
// 事务模型：核在 MEM 级发出一拍 req 脉冲，等待 ack；本模块完成一次完整的
// AXI4-Lite 读或写后回一拍 ack。地址/数据在事务期间保持不变。
//
// 不做 outstanding、不做乱序，一次只有一笔在途事务 —— 与顺序单核匹配。
//============================================================================
module rv_axi_lite_master (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- 核侧 ----------------
    input  wire        req,
    input  wire        we,
    input  wire [31:0] addr,
    input  wire [3:0]  strb,
    input  wire [31:0] wdata,
    output reg         ack,
    output reg  [31:0] rdata,

    // ---------------- AXI4-Lite 主口 ----------------
    output wire [31:0] m_awaddr,
    output wire        m_awvalid,
    input  wire        m_awready,

    output wire [31:0] m_wdata,
    output wire [3:0]  m_wstrb,
    output wire        m_wvalid,
    input  wire        m_wready,

    // m_bresp/m_rresp 有意不消费（2026-12-13 review F8 注记）：单发主桥下合法
    // 访问恒 OKAY；核侧 SLVERR（如跨侧写 mailbox {0C,10,14}）不产生机器异常，
    // 经超时看门狗 dbg_timeout 粘滞暴露。如需错误传播在此扩展。
    input  wire [1:0]  m_bresp,
    input  wire        m_bvalid,
    output wire        m_bready,

    output wire [31:0] m_araddr,
    output wire        m_arvalid,
    input  wire        m_arready,

    input  wire [31:0] m_rdata,
    input  wire [1:0]  m_rresp,   // 有意忽略，见上方 m_bresp 注释
    input  wire        m_rvalid,
    output wire        m_rready,

    // ---------------- 调试观测（A2 插桩） ----------------
    output reg  [2:0]  dbg_state,      // 1=WA 2=WD 3=WB 4=RA 5=RD
    output reg         dbg_timeout     // 超时粘滞标志
);

    localparam [2:0] S_IDLE = 3'd0,
                     S_WA   = 3'd1,
                     S_WD   = 3'd2,
                     S_WB   = 3'd3,
                     S_RA   = 3'd4,
                     S_RD   = 3'd5;

    reg [2:0]  st;
    reg [31:0] addr_q, wdata_q;
    reg [3:0]  strb_q;

    // 超时计数：任一等待态持续 16'hFFFF 拍视为悬挂，强制 ack 退出，
    // 避免 CPU 永久等待（插桩目的：让故障可观测而非死锁）
    reg  [15:0] to_cnt;
    wire        to_hit = (st != S_IDLE) && (to_cnt == 16'hFFFF);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)        to_cnt <= 16'd0;
        else if (st == S_IDLE) to_cnt <= 16'd0;
        else               to_cnt <= to_cnt + 16'd1;
    end

    assign m_awaddr  = addr_q;
    assign m_araddr  = addr_q;
    assign m_wdata   = wdata_q;
    assign m_wstrb   = strb_q;

    assign m_awvalid = (st == S_WA);
    assign m_wvalid  = (st == S_WD);
    assign m_bready  = (st == S_WB);
    assign m_arvalid = (st == S_RA);
    assign m_rready  = (st == S_RD);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st      <= S_IDLE;
            ack     <= 1'b0;
            rdata   <= 32'd0;
            addr_q  <= 32'd0;
            wdata_q <= 32'd0;
            strb_q  <= 4'd0;
            dbg_state   <= S_IDLE;
            dbg_timeout <= 1'b0;
        end else begin
            ack         <= 1'b0;
            dbg_state   <= st;
            if (to_hit) begin
                dbg_timeout <= 1'b1;
                ack         <= 1'b1;
                st          <= S_IDLE;
            end else
            case (st)
                S_IDLE: begin
                    if (req) begin
                        addr_q  <= addr;
                        wdata_q <= wdata;
                        strb_q  <= strb;
                        st      <= we ? S_WA : S_RA;
                    end
                end

                S_WA: if (m_awready) st <= S_WD;

                S_WD: if (m_wready) st <= S_WB;

                S_WB: begin
                    if (m_bvalid) begin
                        st  <= S_IDLE;
                        ack <= 1'b1;
                    end
                end

                S_RA: if (m_arready) st <= S_RD;

                S_RD: begin
                    if (m_rvalid) begin
                        rdata <= m_rdata;
                        st    <= S_IDLE;
                        ack   <= 1'b1;
                    end
                end

                default: st <= S_IDLE;
            endcase
        end
    end

endmodule
