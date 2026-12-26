//============================================================================
// rv_bram_port_mux.v - BRAM 端口 B 双用户仲裁（bram_slv 与 rv_dma 分时共享）
//
// 仲裁策略：CPU 侧（rv_axi_lite_bram_slv）严格优先，零延迟直通——其 FSM
// 时序契约（S_RD 发访问、S_RR 采 b_rdata）完全不受影响；DMA 仅在 slv 空闲
// 拍服务（cand = d_req && !s_en），组合 launch 脉冲与访问同拍给出。
//
// DMA 用户协议（rv_dma 已按此实现）：
//   * req 电平保持，payload（we/addr/wdata）自断言起稳定，直到看到 launch
//   * 推进只允许发生在 launch 拍（时钟沿更新 payload，与提交沿重合，
//     杜绝重复服务/数据撕裂）
//   * 读数据：launch 下一拍 rvalid=1，rdata 即 BRAM 输出寄存器值
//     （该拍内即使 slv 发起新访问，BRAM 也要到下一拍沿才覆写，采样安全）
//
//  starvation 说明：slv 持续占用时 DMA 等待——实际 slv 活动稀疏，v1 接受；
//  如需硬性公平可加等待计数强制让渡（后续增强）。
//============================================================================
module rv_bram_port_mux (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- slv 侧（rv_axi_lite_bram_slv 的组合输出） ----------------
    input  wire        s_en,
    input  wire [13:0] s_addr,
    input  wire        s_we,
    input  wire [3:0]  s_be,
    input  wire [31:0] s_wdata,

    // ---------------- DMA 用户侧 ----------------
    input  wire        d_req,
    input  wire        d_we,
    input  wire [13:0] d_addr,
    input  wire [31:0] d_wdata,
    output wire        d_launch,    // 组合脉冲：本拍 BRAM 口被 DMA 驱动（当拍沿提交）
    output wire        d_rvalid,    // 寄存脉冲：d_rdata 为上一拍 launch 读的返回数据
    output wire [31:0] d_rdata,

    // ---------------- 端口侧（-> rv_bram_dp 端口 B / TB 行为模型） ----------------
    output wire [13:0] p_addr,
    output wire        p_en,
    output wire        p_we,
    output wire [3:0]  p_be,
    output wire [31:0] p_wdata,
    input  wire [31:0] p_rdata
);

    //------------------------------------------------------------------------
    // 组合服务判决：CPU 严格优先
    //------------------------------------------------------------------------
    wire cand = d_req && !s_en;

    reg rd_pend_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) rd_pend_q <= 1'b0;
        else        rd_pend_q <= cand && !d_we;
    end

    assign p_addr  = cand ? d_addr  : s_addr;
    assign p_en    = cand ? 1'b1    : s_en;
    assign p_we    = cand ? d_we    : s_we;
    assign p_be    = cand ? 4'hF    : s_be;
    assign p_wdata = cand ? d_wdata : s_wdata;

    assign d_launch = cand;
    assign d_rvalid = rd_pend_q;
    assign d_rdata  = p_rdata;    // launch 下一拍仍保持 DMA 读结果（见文件头）

endmodule