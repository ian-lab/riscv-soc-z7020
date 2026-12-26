//============================================================================
// rv_axi_lite_demux.v - 1 主 N 从的 AXI4-Lite 解复用（地址译码由上层给出）
//
// aw_sel / ar_sel 为独热选择向量，由 SoC 顶层根据地址组合译码得到。
// 由于主机在整个事务期间保持地址不变，选择向量天然稳定，无需额外锁存。
//============================================================================
module rv_axi_lite_demux #(
    parameter N = 5
)(
    // ---------------- 地址选择（独热） ----------------
    input  wire [N-1:0]  aw_sel,
    input  wire [N-1:0]  ar_sel,

    // ---------------- 主口 ----------------
    input  wire [31:0]   m_awaddr,
    input  wire          m_awvalid,
    output wire          m_awready,
    input  wire [31:0]   m_wdata,
    input  wire [3:0]    m_wstrb,
    input  wire          m_wvalid,
    output wire          m_wready,
    output wire [1:0]    m_bresp,
    output wire          m_bvalid,
    input  wire          m_bready,
    input  wire [31:0]   m_araddr,
    input  wire          m_arvalid,
    output wire          m_arready,
    output wire [31:0]   m_rdata,
    output wire [1:0]    m_rresp,
    output wire          m_rvalid,
    input  wire          m_rready,

    // ---------------- 从口（打包） ----------------
    output wire [N*32-1:0] s_awaddr,
    output wire [N-1:0]    s_awvalid,
    input  wire [N-1:0]    s_awready,

    output wire [N*32-1:0] s_wdata,
    output wire [N*4-1:0]  s_wstrb,
    output wire [N-1:0]    s_wvalid,
    input  wire [N-1:0]    s_wready,

    input  wire [N*2-1:0]  s_bresp,
    input  wire [N-1:0]    s_bvalid,
    output wire [N-1:0]    s_bready,

    output wire [N*32-1:0] s_araddr,
    output wire [N-1:0]    s_arvalid,
    input  wire [N-1:0]    s_arready,

    input  wire [N*32-1:0] s_rdata,
    input  wire [N*2-1:0]  s_rresp,
    input  wire [N-1:0]    s_rvalid,
    output wire [N-1:0]    s_rready
);

    genvar i;

    generate
        for (i = 0; i < N; i = i + 1) begin : g_slv
            assign s_awaddr [i*32 +: 32] = m_awaddr;
            assign s_wdata  [i*32 +: 32] = m_wdata;
            assign s_wstrb  [i*4  +: 4 ] = m_wstrb;
            assign s_araddr [i*32 +: 32] = m_araddr;

            assign s_awvalid[i] = m_awvalid & aw_sel[i];
            assign s_wvalid [i] = m_wvalid  & aw_sel[i];
            assign s_bready [i] = m_bready  & aw_sel[i];
            assign s_arvalid[i] = m_arvalid & ar_sel[i];
            assign s_rready [i] = m_rready  & ar_sel[i];
        end
    endgenerate

    // 返回路径：按选择向量归约
    assign m_awready = |(s_awready & aw_sel);
    assign m_wready  = |(s_wready  & aw_sel);
    assign m_arready = |(s_arready & ar_sel);

    assign m_bvalid  = |(s_bvalid  & aw_sel);
    assign m_rvalid  = |(s_rvalid  & ar_sel);

    reg [1:0] bresp_m, rresp_m;
    reg [31:0] rdata_m;
    integer k;

    always @(*) begin
        bresp_m = 2'b00;
        rresp_m = 2'b00;
        rdata_m = 32'd0;
        for (k = 0; k < N; k = k + 1) begin
            if (aw_sel[k]) bresp_m = s_bresp[k*2 +: 2];
            if (ar_sel[k]) begin
                rresp_m = s_rresp[k*2 +: 2];
                rdata_m = s_rdata[k*32 +: 32];
            end
        end
    end

    assign m_bresp = bresp_m;
    assign m_rresp = rresp_m;
    assign m_rdata = rdata_m;

endmodule
