//============================================================================
// axi_lite_checker.v - AXI4-Lite 协议检查器（仅仿真）
//
// 覆盖 AMBA AXI4-Lite 中最容易被写错的几条规则：
//   1. VALID 一旦置起必须保持到 READY（不得中途撤销）
//   2. VALID 期间地址/数据必须稳定
//   3. 响应不得多于请求（B 对应写、R 对应读）
//   4. 读写地址不得在握手前变化
//   5. 响应期间 RDATA 稳定
//
// 该文件只进仿真，不进综合；Vivado 不支持 SVA。
//============================================================================
`timescale 1ns/1ps

module axi_lite_checker #(
    parameter NAME = "axi"
)(
    input  wire        clk,
    input  wire        rst_n,

    input  wire [31:0] awaddr,
    input  wire        awvalid,
    input  wire        awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wvalid,
    input  wire        wready,
    input  wire [1:0]  bresp,
    input  wire        bvalid,
    input  wire        bready,
    input  wire [31:0] araddr,
    input  wire        arvalid,
    input  wire        arready,
    input  wire [31:0] rdata,
    input  wire [1:0]  rresp,
    input  wire        rvalid,
    input  wire        rready
);

    //------------------------------------------------------------------------
    // 请求/响应计数
    //
    // 注意：AXI4-Lite 允许 AW 与 W 在不同周期握手，因此"一笔写"的计数
    // 必须等两者都完成后再加一，不能要求同拍。
    //------------------------------------------------------------------------
    integer w_req = 0;
    integer b_rsp = 0;
    integer r_req = 0;
    integer r_rsp = 0;

    reg aw_ok = 1'b0;
    reg w_ok  = 1'b0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_req <= 0;
            b_rsp <= 0;
            r_req <= 0;
            r_rsp <= 0;
            aw_ok <= 1'b0;
            w_ok  <= 1'b0;
        end else begin
            if (awvalid && awready) aw_ok <= 1'b1;
            if (wvalid  && wready)  w_ok  <= 1'b1;

            // 两者齐备：计一笔写请求，并复位标志
            if ((aw_ok || (awvalid && awready)) && (w_ok || (wvalid && wready))) begin
                w_req <= w_req + 1;
                aw_ok <= 1'b0;
                w_ok  <= 1'b0;
            end

            if (bvalid && bready) b_rsp <= b_rsp + 1;
            if (arvalid && arready) r_req <= r_req + 1;
            if (rvalid && rready) r_rsp <= r_rsp + 1;
        end
    end

    //------------------------------------------------------------------------
    // 断言
    //------------------------------------------------------------------------
    // 1. VALID 保持与地址稳定
    property p_aw_hold;
        @(posedge clk) disable iff (!rst_n)
        (awvalid && !awready) |=> (awvalid && $stable(awaddr));
    endproperty

    property p_w_hold;
        @(posedge clk) disable iff (!rst_n)
        (wvalid && !wready) |=> (wvalid && $stable(wdata) && $stable(wstrb));
    endproperty

    property p_ar_hold;
        @(posedge clk) disable iff (!rst_n)
        (arvalid && !arready) |=> (arvalid && $stable(araddr));
    endproperty

    // 2. 响应期间数据稳定
    property p_r_hold;
        @(posedge clk) disable iff (!rst_n)
        (rvalid && !rready) |=> (rvalid && $stable(rdata) && $stable(rresp));
    endproperty

    property p_b_hold;
        @(posedge clk) disable iff (!rst_n)
        (bvalid && !bready) |=> (bvalid && $stable(bresp));
    endproperty

    // 3. 响应不得多于请求
    property p_b_count;
        @(posedge clk) disable iff (!rst_n)
        (bvalid && bready) |-> (b_rsp < w_req);
    endproperty

    property p_r_count;
        @(posedge clk) disable iff (!rst_n)
        (rvalid && rready) |-> (r_rsp < r_req);
    endproperty

    // 4. VALID 不得为 X
    property p_valid_known;
        @(posedge clk) disable iff (!rst_n)
        !$isunknown({awvalid, wvalid, bvalid, arvalid, rvalid});
    endproperty

    always @(posedge clk) begin
        if (rst_n) begin
            a_aw_hold: assert property (p_aw_hold)
                else $error("[%s] AWVALID 撤销或 AWADDR 在握手前变化", NAME);
            a_w_hold: assert property (p_w_hold)
                else $error("[%s] WVALID 撤销或 WDATA/WSTRB 在握手前变化", NAME);
            a_ar_hold: assert property (p_ar_hold)
                else $error("[%s] ARVALID 撤销或 ARADDR 在握手前变化", NAME);
            a_r_hold: assert property (p_r_hold)
                else $error("[%s] RVALID 撤销或 RDATA 变化", NAME);
            a_b_hold: assert property (p_b_hold)
                else $error("[%s] BVALID 撤销或 BRESP 变化", NAME);
            a_b_count: assert property (p_b_count)
                else $error("[%s] BRESP 多于 AW+W 握手", NAME);
            a_r_count: assert property (p_r_count)
                else $error("[%s] RRESP 多于 AR 握手", NAME);
            a_valid: assert property (p_valid_known)
                else $error("[%s] VALID 出现 X", NAME);
        end
    end

    //------------------------------------------------------------------------
    // 统计信息
    //------------------------------------------------------------------------
    final begin
        $display("[%s] AXI4-Lite 统计：写 %0d 笔，读 %0d 笔", NAME, w_req, r_req);
    end

endmodule
