//============================================================================
// tb_dma.v - P5 DMA 通路单元测试（纯仿真，不依赖 Vivado/PS7）
//
// DUT 集群（拓扑镜像 riscv_soc.v 的 P5 互联）：
//   * 真实模块：rv_ddr_slv、rv_axi_lite_bram_slv、rv_ddr_arb、rv_dma、
//     rv_bram_port_mux
//   * 行为模型：假 DDR（PS 视图 0x1xxx_xxxx 窗口，含共享口地址合法性检查，
//     读/写响应流水线模拟 HP0 延迟）+ 假 BRAM（端口 B 语义对齐 rv_bram_dp：
//     en&&!we 寄存读、按字节使能写）
//
// 数据通路：
//   CPU-DDR 代理(m1) -> ddr_slv s_* --w_a_*--> rv_ddr_arb --w_sh_*--> 假 DDR
//   rv_dma DDR 主口 --w_d_*--> rv_ddr_arb /
//   CPU-BRAM 代理(m2) -> bram_slv（b 侧 w_bs_*）-> mux s 侧；
//   rv_dma BRAM 用户口(w_db_*) -> mux d 侧；mux p 侧(w_mx_*) -> 假 BRAM。
//   模型读数据同时回灌 mux p_rdata 与 slv b_rdata（镜像 u_bram b_rdata
//   直返拓扑：slv 采数不经过 mux 输出选择）。
//
// 测试项：
//   T1 复位默认值 / 寄存器回读 / 错误码 1,2,3,4,6 / busy 期间配置忽略
//   T2 DDR->BRAM 4KB    T3 BRAM->DDR 4KB    T4 DDR->DDR 8KB
//   T5 并发：16KB 大搬移 || CPU 毒读/涂鸦写/BRAM 混合流量（+分支杀手看门狗）
//   T6 传输中途复位恢复（64KB DDR->DDR）
//   T7 背靠背传输 + 错误注入恢复（成功 GO 清 err/done）
//
// 回归纪律：除 RESULT 行外，必须 grep 运行日志中的 ERROR/FATAL。
//============================================================================
`timescale 1ns/1ps

module tb_dma;

    localparam CLK_PERIOD = 20;        // 50 MHz

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #(CLK_PERIOD/2) clk = ~clk;

    integer errors = 0;
    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    //------------------------------------------------------------------------
    // 测试地址（SoC 视图；DDR 侧由 slv/DMA 做 -0x3000_0000 转换后上共享口）
    //------------------------------------------------------------------------
    localparam [31:0] DDR_SRC     = 32'h4000_2000;   // 图案源区（4KB）
    localparam [31:0] DDR_T3_DST  = 32'h4000_6000;   // T3 目的（4KB）
    localparam [31:0] DDR_DST_A   = 32'h4000_8000;   // T4 目的（8KB）
    localparam [31:0] DDR_DST_B   = 32'h4000_C000;   // T1-busy/T6 目的
    localparam [31:0] DDR_POISON  = 32'h4001_0000;   // T5 毒区（16KB）
    localparam [31:0] DDR_SCRATCH = 32'h4002_0000;   // T5 CPU 涂鸦区
    localparam [31:0] DDR_T6_DST  = 32'h4001_4000;   // T6 专用目的（48KB，避开 SRC/毒区/涂鸦区）
    localparam [31:0] BRM_A = 32'h0000_1000;         // T2 目的（4KB）
    localparam [31:0] BRM_B = 32'h0000_4000;         // T3 源 / T5 混流（4KB）
    localparam [31:0] BRM_C = 32'h0000_6000;         // T5 目的（16KB）

    function [31:0] mk_pat(input [31:0] i);
        begin
            mk_pat = 32'h1234_5678 ^ (i * 32'h9E37_79B9) ^ (i << 7);
        end
    endfunction

    //------------------------------------------------------------------------
    // CPU 侧代理 1：DDR 访问（驱动 rv_ddr_slv s_* AXI4-Lite）
    //------------------------------------------------------------------------
    reg         m1_awvalid = 1'b0;
    reg [31:0]  m1_awaddr  = 32'd0;
    wire        m1_awready;
    reg [31:0]  m1_wdata   = 32'd0;
    reg [3:0]   m1_wstrb   = 4'hF;
    reg         m1_wvalid  = 1'b0;
    wire        m1_wready;
    wire [1:0]  m1_bresp;
    wire        m1_bvalid;
    reg         m1_bready  = 1'b0;
    reg         m1_arvalid = 1'b0;
    reg [31:0]  m1_araddr  = 32'd0;
    wire        m1_arready;
    wire [31:0] m1_rdata;
    wire [1:0]  m1_rresp;
    wire        m1_rvalid;
    reg         m1_rready  = 1'b0;
    reg [31:0]  g_m1_rdata;      // m1_read 回读值

    //------------------------------------------------------------------------
    // CPU 侧代理 2：BRAM 访问（驱动 rv_axi_lite_bram_slv）
    //------------------------------------------------------------------------
    reg         m2_awvalid = 1'b0;
    reg [31:0]  m2_awaddr  = 32'd0;
    wire        m2_awready;
    reg [31:0]  m2_wdata   = 32'd0;
    reg [3:0]   m2_wstrb   = 4'hF;
    reg         m2_wvalid  = 1'b0;
    wire        m2_wready;
    wire [1:0]  m2_bresp;
    wire        m2_bvalid;
    reg         m2_bready  = 1'b0;
    reg         m2_arvalid = 1'b0;
    reg [31:0]  m2_araddr  = 32'd0;
    wire        m2_arready;
    wire [31:0] m2_rdata;
    wire [1:0]  m2_rresp;
    wire        m2_rvalid;
    reg         m2_rready  = 1'b0;
    reg [31:0]  g_m2_rdata;      // m2_read 回读值

    //------------------------------------------------------------------------
    // 互联线网
    //------------------------------------------------------------------------
    // slv <-> arb（owner A，CPU 侧）
    wire [31:0] w_a_awaddr, w_a_wdata, w_a_araddr, w_a_rdata;
    wire        w_a_awvalid, w_a_awready, w_a_wvalid, w_a_wready;
    wire [3:0]  w_a_wstrb;
    wire [1:0]  w_a_bresp, w_a_rresp;
    wire        w_a_bvalid, w_a_bready, w_a_arvalid, w_a_arready;
    wire        w_a_rvalid, w_a_rready;
    // dma <-> arb（owner D）
    wire [31:0] w_d_awaddr, w_d_wdata, w_d_araddr, w_d_rdata;
    wire        w_d_awvalid, w_d_awready, w_d_wvalid, w_d_wready;
    wire [3:0]  w_d_wstrb;
    wire [1:0]  w_d_bresp, w_d_rresp;
    wire        w_d_bvalid, w_d_bready, w_d_arvalid, w_d_arready;
    wire        w_d_rvalid, w_d_rready;
    // arb <-> 假 DDR（共享口 -> HP0 方向）
    wire [31:0] w_sh_awaddr, w_sh_wdata, w_sh_araddr, w_sh_rdata;
    wire        w_sh_awvalid, w_sh_awready, w_sh_wvalid, w_sh_wready;
    wire [3:0]  w_sh_wstrb;
    wire [1:0]  w_sh_bresp, w_sh_rresp;
    wire        w_sh_bvalid, w_sh_bready, w_sh_arvalid, w_sh_arready;
    wire        w_sh_rvalid, w_sh_rready;
    // bram_slv b 侧 <-> mux s 侧
    wire [13:0] w_bs_addr;
    wire        w_bs_en, w_bs_we;
    wire [3:0]  w_bs_be;
    wire [31:0] w_bs_wdata;
    // dma BRAM 用户口 <-> mux d 侧
    wire [13:0] w_db_addr;
    wire        w_db_req, w_db_we, w_db_launch, w_db_rvalid;
    wire [31:0] w_db_wdata, w_db_rdata;
    // mux p 侧 -> 假 BRAM
    wire [13:0] w_mx_addr;
    wire        w_mx_en, w_mx_we;
    wire [3:0]  w_mx_be;
    wire [31:0] w_mx_wdata;
    reg  [31:0] fb_rdata;        // 假 BRAM 寄存读数据（直返 slv 与 mux）
    // DMA 寄存器接口激励（镜像 SoC 的 d_req 单拍脉冲 + 窗口 qualify）
    reg         w_regreq = 1'b0;
    reg         w_regwe  = 1'b0;
    reg [7:0]   w_regoft = 8'd0;
    reg [31:0]  w_regwd  = 32'd0;
    reg [3:0]   w_regbe  = 4'hF;
    wire [31:0] w_dmard;
    wire        w_dma_busy;
    reg [31:0]  g_sampled;       // dma_samp 回读值

    //------------------------------------------------------------------------
    // DUT 集群
    //------------------------------------------------------------------------
    rv_ddr_slv u_slv (
        .clk(clk), .rst_n(rst_n),
        .s_awaddr(m1_awaddr), .s_awvalid(m1_awvalid), .s_awready(m1_awready),
        .s_wdata(m1_wdata), .s_wstrb(m1_wstrb), .s_wvalid(m1_wvalid), .s_wready(m1_wready),
        .s_bresp(m1_bresp), .s_bvalid(m1_bvalid), .s_bready(m1_bready),
        .s_araddr(m1_araddr), .s_arvalid(m1_arvalid), .s_arready(m1_arready),
        .s_rdata(m1_rdata), .s_rresp(m1_rresp), .s_rvalid(m1_rvalid), .s_rready(m1_rready),
        .m_awaddr(w_a_awaddr), .m_awvalid(w_a_awvalid), .m_awready(w_a_awready),
        .m_wdata(w_a_wdata), .m_wstrb(w_a_wstrb), .m_wvalid(w_a_wvalid), .m_wready(w_a_wready),
        .m_bresp(w_a_bresp), .m_bvalid(w_a_bvalid), .m_bready(w_a_bready),
        .m_araddr(w_a_araddr), .m_arvalid(w_a_arvalid), .m_arready(w_a_arready),
        .m_rdata(w_a_rdata), .m_rresp(w_a_rresp), .m_rvalid(w_a_rvalid), .m_rready(w_a_rready),
        .dbg_cnts(), .dbg_araddr()
    );

    rv_axi_lite_bram_slv #(.ADDR_W(14)) u_bslv (
        .clk(clk), .rst_n(rst_n),
        .awaddr(m2_awaddr), .awvalid(m2_awvalid), .awready(m2_awready),
        .wdata(m2_wdata), .wstrb(m2_wstrb), .wvalid(m2_wvalid), .wready(m2_wready),
        .bresp(), .bvalid(m2_bvalid), .bready(m2_bready),
        .araddr(m2_araddr), .arvalid(m2_arvalid), .arready(m2_arready),
        .rdata(m2_rdata), .rresp(), .rvalid(m2_rvalid), .rready(m2_rready),
        .b_addr(w_bs_addr), .b_en(w_bs_en), .b_we(w_bs_we),
        .b_be(w_bs_be), .b_wdata(w_bs_wdata), .b_rdata(fb_rdata)
    );

    rv_ddr_arb #(.FIFO_DEPTH(8)) u_arb (
        .clk(clk), .rst_n(rst_n),
        .a_awaddr(w_a_awaddr), .a_awvalid(w_a_awvalid), .a_awready(w_a_awready),
        .a_wdata(w_a_wdata), .a_wstrb(w_a_wstrb), .a_wvalid(w_a_wvalid), .a_wready(w_a_wready),
        .a_bresp(w_a_bresp), .a_bvalid(w_a_bvalid), .a_bready(w_a_bready),
        .a_araddr(w_a_araddr), .a_arvalid(w_a_arvalid), .a_arready(w_a_arready),
        .a_rdata(w_a_rdata), .a_rresp(w_a_rresp), .a_rvalid(w_a_rvalid), .a_rready(w_a_rready),
        .d_awaddr(w_d_awaddr), .d_awvalid(w_d_awvalid), .d_awready(w_d_awready),
        .d_wdata(w_d_wdata), .d_wstrb(w_d_wstrb), .d_wvalid(w_d_wvalid), .d_wready(w_d_wready),
        .d_bresp(w_d_bresp), .d_bvalid(w_d_bvalid), .d_bready(w_d_bready),
        .d_araddr(w_d_araddr), .d_arvalid(w_d_arvalid), .d_arready(w_d_arready),
        .d_rdata(w_d_rdata), .d_rresp(w_d_rresp), .d_rvalid(w_d_rvalid), .d_rready(w_d_rready),
        .sh_awaddr(w_sh_awaddr), .sh_awvalid(w_sh_awvalid), .sh_awready(w_sh_awready),
        .sh_wdata(w_sh_wdata), .sh_wstrb(w_sh_wstrb), .sh_wvalid(w_sh_wvalid), .sh_wready(w_sh_wready),
        .sh_bresp(w_sh_bresp), .sh_bvalid(w_sh_bvalid), .sh_bready(w_sh_bready),
        .sh_arvalid(w_sh_arvalid), .sh_araddr(w_sh_araddr), .sh_arready(w_sh_arready),
        .sh_rdata(w_sh_rdata), .sh_rresp(w_sh_rresp), .sh_rvalid(w_sh_rvalid), .sh_rready(w_sh_rready)
    );

    rv_dma #(.DDR_EN(1), .RD_CAP(4), .WR_CAP(2)) u_dma (
        .clk(clk), .rst_n(rst_n),
        .reg_req(w_regreq), .reg_we(w_regwe), .reg_off(w_regoft),
        .reg_wdata(w_regwd), .reg_be(w_regbe), .reg_rdata(w_dmard),
        .d_awaddr(w_d_awaddr), .d_awvalid(w_d_awvalid), .d_awready(w_d_awready),
        .d_wdata(w_d_wdata), .d_wstrb(w_d_wstrb), .d_wvalid(w_d_wvalid), .d_wready(w_d_wready),
        .d_bresp(w_d_bresp), .d_bvalid(w_d_bvalid), .d_bready(w_d_bready),
        .d_araddr(w_d_araddr), .d_arvalid(w_d_arvalid), .d_arready(w_d_arready),
        .d_rdata(w_d_rdata), .d_rresp(w_d_rresp), .d_rvalid(w_d_rvalid), .d_rready(w_d_rready),
        .b_addr(w_db_addr), .b_req(w_db_req), .b_we(w_db_we), .b_wdata(w_db_wdata),
        .b_launch(w_db_launch), .b_rvalid(w_db_rvalid), .b_rdata(w_db_rdata),
        .busy(w_dma_busy)
    );

    rv_bram_port_mux u_mux (
        .clk(clk), .rst_n(rst_n),
        .s_en(w_bs_en), .s_addr(w_bs_addr), .s_we(w_bs_we), .s_be(w_bs_be), .s_wdata(w_bs_wdata),
        .d_req(w_db_req), .d_we(w_db_we), .d_addr(w_db_addr), .d_wdata(w_db_wdata),
        .d_launch(w_db_launch), .d_rvalid(w_db_rvalid), .d_rdata(w_db_rdata),
        .p_addr(w_mx_addr), .p_en(w_mx_en), .p_we(w_mx_we), .p_be(w_mx_be), .p_wdata(w_mx_wdata),
        .p_rdata(fb_rdata)
    );

    //------------------------------------------------------------------------
    // 假 BRAM：端口 B 语义对齐 rv_bram_dp（en&&we 按字节写；en&&!we 寄存读）
    //------------------------------------------------------------------------
    reg [31:0] fb_ram [0:16383];
    integer fi;
    initial begin
        for (fi = 0; fi < 16384; fi = fi + 1) fb_ram[fi] = 32'd0;
    end
    always @(posedge clk) begin
        if (w_mx_en && w_mx_we) begin
            if (w_mx_be[0]) fb_ram[w_mx_addr][7:0]   <= w_mx_wdata[7:0];
            if (w_mx_be[1]) fb_ram[w_mx_addr][15:8]  <= w_mx_wdata[15:8];
            if (w_mx_be[2]) fb_ram[w_mx_addr][23:16] <= w_mx_wdata[23:16];
            if (w_mx_be[3]) fb_ram[w_mx_addr][31:24] <= w_mx_wdata[31:24];
        end
        if (w_mx_en && !w_mx_we) fb_rdata <= fb_ram[w_mx_addr];
    end

    //------------------------------------------------------------------------
    // 假 DDR：PS 视图窗口 0x1000_0000..0x1003_FFFF
    // （SoC 视图 0x4000_0000..0x4003_FFFF，bits[17:2] 两视图一致）。
    // 共享口地址合法性检查可捕获未做 -0x3000_0000 转换的泄漏地址。
    // 读流水线 LAT_RD 级 / 写响应流水线 LAT_WR 级，均 stall-aware。
    //------------------------------------------------------------------------
    localparam LAT_RD = 6;
    localparam LAT_WR = 8;

    reg [31:0] dd_ram [0:65535];
    integer di;
    initial begin
        for (di = 0; di < 65536; di = di + 1) dd_ram[di] = 32'hDEAD_BEEF;
    end

    // ---- 读通道 ----
    reg         rd_v [0:LAT_RD-1];
    reg [31:0]  rd_a [0:LAT_RD-1];
    integer ri;
    wire ar_hs     = w_sh_arvalid && w_sh_arready;
    wire rd_tail_ok = !rd_v[LAT_RD-1] || w_sh_rready;
    assign w_sh_arready = rd_tail_ok;
    assign w_sh_rvalid  = rd_v[LAT_RD-1];
    assign w_sh_rdata   = dd_ram[rd_a[LAT_RD-1][17:2]];   // 尾址直读 RAM（响应拍内容早已稳定）
    assign w_sh_rresp   = 2'b00;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            for (ri = 0; ri < LAT_RD; ri = ri + 1) begin
                rd_v[ri] <= 1'b0;
                rd_a[ri] <= 32'd0;
            end
        end else if (rd_tail_ok) begin
            for (ri = LAT_RD-1; ri >= 1; ri = ri - 1) begin
                rd_v[ri] <= rd_v[ri-1];
                rd_a[ri] <= rd_a[ri-1];
            end
            rd_v[0] <= w_sh_arvalid;
            rd_a[0] <= w_sh_araddr;
        end
    end

    always @(posedge clk) begin
        if (rst_n && ar_hs && (w_sh_araddr[31:18] != 14'h0400)) begin
            $display("[DDR_RESP %t] ERROR: AR addr outside PS window: %08x", $time, w_sh_araddr);
            errors = errors + 1;
        end
    end

    // ---- 写通道：AW 锁存 + W 提交（按 strb 合并）+ B 延迟管 ----
    reg         aw_latched = 1'b0;
    reg [31:0]  wr_addr_q  = 32'd0;
    reg         bp_v [0:LAT_WR-1];
    integer wi2;
    wire aw_hs    = w_sh_awvalid && w_sh_awready;
    wire b_tail_ok = !bp_v[LAT_WR-1] || w_sh_bready;
    wire w_commit  = w_sh_wvalid && w_sh_wready;
    // AW&W 同拍提交必须直接用在线 awaddr（wr_addr_q 当拍尚未更新）
    wire [31:0] commit_addr = (w_sh_awvalid && w_sh_awready) ? w_sh_awaddr : wr_addr_q;
    wire [15:0] commit_idx  = commit_addr[17:2];

    assign w_sh_awready = 1'b1;
    assign w_sh_wready  = aw_latched && b_tail_ok;
    assign w_sh_bvalid  = bp_v[LAT_WR-1];
    assign w_sh_bresp   = 2'b00;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_latched <= 1'b0;
            wr_addr_q  <= 32'd0;
            for (wi2 = 0; wi2 < LAT_WR; wi2 = wi2 + 1) bp_v[wi2] <= 1'b0;
        end else begin
            if (aw_hs) begin
                aw_latched <= 1'b1;
                wr_addr_q  <= w_sh_awaddr;
            end
            if (w_commit) begin
                aw_latched <= 1'b0;
                if (w_sh_wstrb[0]) dd_ram[commit_idx][7:0]   <= w_sh_wdata[7:0];
                if (w_sh_wstrb[1]) dd_ram[commit_idx][15:8]  <= w_sh_wdata[15:8];
                if (w_sh_wstrb[2]) dd_ram[commit_idx][23:16] <= w_sh_wdata[23:16];
                if (w_sh_wstrb[3]) dd_ram[commit_idx][31:24] <= w_sh_wdata[31:24];
            end
            if (b_tail_ok) begin
                for (wi2 = LAT_WR-1; wi2 >= 1; wi2 = wi2 - 1) bp_v[wi2] <= bp_v[wi2-1];
                bp_v[0] <= w_commit;
            end
        end
    end

    always @(posedge clk) begin
        if (rst_n && aw_hs && (w_sh_awaddr[31:18] != 14'h0400)) begin
            $display("[DDR_RESP %t] ERROR: AW addr outside PS window: %08x", $time, w_sh_awaddr);
            errors = errors + 1;
        end
    end

    //------------------------------------------------------------------------
    // 共享口协议监视器：valid&&!ready 期间 payload 必须稳定、valid 不得撤销
    //------------------------------------------------------------------------
    reg p_awvalid, p_wvalid, p_arvalid;
    reg p_awready, p_wready, p_arready;
    reg [31:0] p_awaddr, p_wdata, p_araddr;
    reg [3:0]  p_wstrb;
    always @(posedge clk) begin
        if (rst_n) begin
            if (p_awvalid && !p_awready) begin
                if ((w_sh_awvalid !== p_awvalid) || (w_sh_awaddr !== p_awaddr)) begin
                    $display("[MON %t] ERROR: AW payload changed before handshake", $time);
                    errors = errors + 1;
                end
            end
            if (p_wvalid && !p_wready) begin
                if ((w_sh_wvalid !== p_wvalid) || (w_sh_wdata !== p_wdata) || (w_sh_wstrb !== p_wstrb)) begin
                    $display("[MON %t] ERROR: W payload changed before handshake", $time);
                    errors = errors + 1;
                end
            end
            if (p_arvalid && !p_arready) begin
                if ((w_sh_arvalid !== p_arvalid) || (w_sh_araddr !== p_araddr)) begin
                    $display("[MON %t] ERROR: AR payload changed before handshake", $time);
                    errors = errors + 1;
                end
            end
        end
        p_awvalid <= w_sh_awvalid; p_awready <= w_sh_awready; p_awaddr <= w_sh_awaddr;
        p_wvalid  <= w_sh_wvalid;  p_wready  <= w_sh_wready;  p_wdata  <= w_sh_wdata;
        p_wstrb   <= w_sh_wstrb;
        p_arvalid <= w_sh_arvalid; p_arready <= w_sh_arready; p_araddr <= w_sh_araddr;
    end

    //------------------------------------------------------------------------
    // 全局空闲看门狗：连续 >5M 拍无任何活动 => 挂死判定（一次性）
    //------------------------------------------------------------------------
    integer idle_cnt = 0;
    reg wd_fired = 1'b0;
    wire any_act = w_sh_awvalid || w_sh_wvalid || w_sh_arvalid || w_sh_bvalid ||
                   w_regreq || w_dma_busy || w_db_req ||
                   m1_awvalid || m1_wvalid || m1_arvalid ||
                   m2_awvalid || m2_wvalid || m2_arvalid;
    always @(posedge clk) begin
        if (!rst_n) begin
            idle_cnt <= 0;
        end else if (any_act) begin
            idle_cnt <= 0;
        end else begin
            idle_cnt <= idle_cnt + 1;
        end
        if ((idle_cnt > 5000000) && !wd_fired) begin
            wd_fired <= 1'b1;
            $display("[DMA_TB] FATAL: idle watchdog fired (cyc=%0d)", cyc);
            errors = errors + 1;
            $finish;
        end
    end

    //------------------------------------------------------------------------
    // CPU 代理任务（DDR 侧 m1 / BRAM 侧 m2）
    // 时序沿用 tb_ddr_path 已验证样式：ready 预拉高，等握手后次拍撤 valid，
    // 响应消费完再撤 ready 并留 2 拍间隔。
    //------------------------------------------------------------------------
    task m1_read(input [31:0] addr);
        begin
            @(posedge clk);
            m1_rready  <= 1'b1;
            m1_arvalid <= 1'b1;
            m1_araddr  <= addr;
            wait (m1_arvalid && m1_arready);
            @(posedge clk);
            m1_arvalid <= 1'b0;
            wait (m1_rvalid);
            @(posedge clk);
            g_m1_rdata = m1_rdata;
            if (m1_rresp !== 2'b00) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: m1 read %08x rresp=%b", $time, addr, m1_rresp);
            end
            m1_rready <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    task m1_write(input [31:0] addr, input [31:0] data);
        begin
            @(posedge clk);
            m1_bready  <= 1'b1;
            m1_awvalid <= 1'b1;
            m1_awaddr  <= addr;
            m1_wvalid  <= 1'b1;
            m1_wdata   <= data;
            wait (m1_awvalid && m1_awready && m1_wvalid && m1_wready);
            @(posedge clk);
            m1_awvalid <= 1'b0;
            m1_wvalid  <= 1'b0;
            wait (m1_bvalid);
            @(posedge clk);
            if (m1_bresp !== 2'b00) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: m1 write %08x bresp=%b", $time, addr, m1_bresp);
            end
            m1_bready <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    task m2_read(input [31:0] addr);
        begin
            @(posedge clk);
            m2_rready  <= 1'b1;
            m2_arvalid <= 1'b1;
            m2_araddr  <= addr;
            wait (m2_arvalid && m2_arready);
            @(posedge clk);
            m2_arvalid <= 1'b0;
            wait (m2_rvalid);
            @(posedge clk);
            g_m2_rdata = m2_rdata;
            if (m2_rresp !== 2'b00) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: m2 read %08x rresp=%b", $time, addr, m2_rresp);
            end
            m2_rready <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    task m2_write(input [31:0] addr, input [31:0] data);
        begin
            @(posedge clk);
            m2_bready  <= 1'b1;
            m2_awvalid <= 1'b1;
            m2_awaddr  <= addr;
            m2_wvalid  <= 1'b1;
            m2_wdata   <= data;
            wait (m2_awvalid && m2_awready && m2_wvalid && m2_wready);
            @(posedge clk);
            m2_awvalid <= 1'b0;
            m2_wvalid  <= 1'b0;
            wait (m2_bvalid);
            @(posedge clk);
            if (m2_bresp !== 2'b00) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: m2 write %08x bresp=%b", $time, addr, m2_bresp);
            end
            m2_bready <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    //------------------------------------------------------------------------
    // DMA 寄存器接口任务（negedge 驱动，reg_req 单拍脉冲；采样走组合 reg_rdata）
    //------------------------------------------------------------------------
    task dma_wr(input [7:0] off, input [31:0] dat);
        begin
            @(negedge clk);
            w_regreq = 1'b1;
            w_regwe  = 1'b1;
            w_regoft = off;
            w_regwd  = dat;
            w_regbe  = 4'hF;
            @(negedge clk);
            w_regreq = 1'b0;
            w_regwe  = 1'b0;
        end
    endtask

    task dma_samp(input [7:0] off);
        begin
            @(negedge clk);
            w_regoft = off;
            #1;
            g_sampled = w_dmard;
        end
    endtask

    // 配置传输参数（不启动）。注意：DIR 与 GO 必须分拍——go_pulse 当拍使用
    // dir_q 寄存值，DIR+GO 同拍写入会按旧方向校验。
    task dma_cfg(input [1:0] dir, input [31:0] src, input [31:0] dst, input [31:0] len);
        begin
            dma_wr(8'h64, src);                    // SRC
            dma_wr(8'h68, dst);                    // DST
            dma_wr(8'h6C, len);                    // LEN
            dma_wr(8'h60, {28'd0, 2'b00, dir});    // CTRL：仅置 DIR（[1:0]=DIR, [2]=GO）
        end
    endtask

    task dma_go(input [1:0] dir);
        begin
            dma_wr(8'h60, {28'd0, 2'b01, dir});    // CTRL：GO（bit2=1, [1:0]=DIR）
        end
    endtask

    task dma_prog(input [1:0] dir, input [31:0] src, input [31:0] dst, input [31:0] len);
        begin
            dma_cfg(dir, src, dst, len);
            dma_go(dir);
        end
    endtask

    // 等待传输结束：先等 busy 上升（护栏 100 拍），再轮询 done/err（上限 max_cyc）。
    // 结束后 g_sampled 为最后一次 STATUS 快照。
    task dma_wait_done(input integer max_cyc);
        integer k;
        reg busy_seen;
        reg fin_seen;
        begin
            busy_seen = 1'b0;
            fin_seen  = 1'b0;
            k = 0;
            while ((k < 100) && !busy_seen) begin
                dma_samp(8'h70);
                if (g_sampled[0]) busy_seen = 1'b1;
                k = k + 1;
            end
            if (!busy_seen) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: busy never rose after GO", $time);
            end
            k = 0;
            while ((k < max_cyc) && !fin_seen) begin
                dma_samp(8'h70);
                if (g_sampled[1] || g_sampled[2]) fin_seen = 1'b1;
                k = k + 1;
            end
            if (!fin_seen) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: transfer not done within %0d cycles", $time, max_cyc);
            end
            dma_samp(8'h70);
        end
    endtask

    //------------------------------------------------------------------------
    // 数据填充/校验任务（SoC 视图地址；模型按 bits[17:2]/[15:2] 索引，
    // 与 -0x3000_0000 转换无关，两视图一致）
    //------------------------------------------------------------------------
    task ddr_fill(input [31:0] base, input [31:0] nbytes, input [31:0] salt);
        integer j;
        begin
            for (j = 0; j < nbytes/4; j = j + 1)
                dd_ram[base[17:2] + j] = mk_pat(salt + j);
        end
    endtask

    task ddr_check(input [31:0] base, input [31:0] nbytes, input [31:0] salt);
        integer j;
        integer bad;
        reg [31:0] got;
        begin
            bad = 0;
            for (j = 0; j < nbytes/4; j = j + 1) begin
                got = dd_ram[base[17:2] + j];
                if (got !== mk_pat(salt + j)) begin
                    if (bad < 5) begin
                        $display("[DMA_TB %t] ERROR: ddr_check %08x+%0d got=%08x want=%08x",
                                 $time, base, j*4, got, mk_pat(salt + j));
                    end
                    bad = bad + 1;
                end
            end
            if (bad > 0) begin
                errors = errors + bad;
                $display("[DMA_TB %t] ERROR: ddr_check %08x mismatches=%0d/%0d words",
                         $time, base, bad, nbytes/4);
            end
        end
    endtask

    task fb_fill(input [31:0] base, input [31:0] nbytes, input [31:0] salt);
        integer j;
        begin
            for (j = 0; j < nbytes/4; j = j + 1)
                fb_ram[base[15:2] + j] = mk_pat(salt + j);
        end
    endtask

    task fb_check(input [31:0] base, input [31:0] nbytes, input [31:0] salt);
        integer j;
        integer bad;
        reg [31:0] got;
        begin
            bad = 0;
            for (j = 0; j < nbytes/4; j = j + 1) begin
                got = fb_ram[base[15:2] + j];
                if (got !== mk_pat(salt + j)) begin
                    if (bad < 5) begin
                        $display("[DMA_TB %t] ERROR: fb_check %08x+%0d got=%08x want=%08x",
                                 $time, base, j*4, got, mk_pat(salt + j));
                    end
                    bad = bad + 1;
                end
            end
            if (bad > 0) begin
                errors = errors + bad;
                $display("[DMA_TB %t] ERROR: fb_check %08x mismatches=%0d/%0d words",
                         $time, base, bad, nbytes/4);
            end
        end
    endtask

    //------------------------------------------------------------------------
    // 寄存器检查助手
    //------------------------------------------------------------------------
    task chk_reg_m(input [7:0] off, input [31:0] exp, input [31:0] mask);
        begin
            dma_samp(off);
            if ((g_sampled & mask) !== (exp & mask)) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: reg %02x readback=%08x expected(masked)=%08x",
                         $time, off, g_sampled, exp & mask);
            end
        end
    endtask

    task chk_reg(input [7:0] off, input [31:0] exp);
        begin
            chk_reg_m(off, exp, 32'hFFFF_FFFF);
        end
    endtask

    // 传输成功收尾形态：done=1、err=0、busy=0
    task chk_status_ok;
        begin
            chk_reg(8'h70, 32'h0000_0002);
        end
    endtask

    task chk_bytes_done(input [31:0] exp);
        begin
            dma_samp(8'h78);
            if (g_sampled !== exp) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: BYTES_DONE=%0d expected=%0d", $time, g_sampled, exp);
            end
        end
    endtask

    task chk_cycles_nonzero;
        begin
            dma_samp(8'h74);
            if (g_sampled == 32'd0) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: CYCLES frozen at 0 after transfer", $time);
            end
        end
    endtask

    //------------------------------------------------------------------------
    // T1：复位默认值 / 错误码 / busy 期间配置忽略
    //------------------------------------------------------------------------
    task t_reset_regs;
        begin
            chk_reg(8'h60, 32'd0);   // CTRL   {29'd0, dir=0, 0}
            chk_reg(8'h64, 32'd0);   // SRC
            chk_reg(8'h68, 32'd0);   // DST
            chk_reg(8'h6C, 32'd0);   // LEN
            chk_reg(8'h70, 32'd0);   // STATUS
            chk_reg(8'h74, 32'd0);   // CYCLES
            chk_reg(8'h78, 32'd0);   // BYTES_DONE
            chk_reg(8'h7C, 32'd0);   // RSV
        end
    endtask

    task t1_errors;
        integer k;
        reg done_seen;
        begin
            $display("[DMA_TB] --- T1 reset values / error codes / busy config-ignore ---");
            t_reset_regs();


            // err6：非法 DIR（最高优先级——即使 src 未对齐也应报 6 而非 1）
            dma_cfg(2'b11, DDR_SRC, BRM_A, 32'd4096);
            dma_go(2'b11);
            repeat (4) @(posedge clk);
            chk_reg_m(8'h70, 32'h0000_0064, 32'h0000_00F7);   // err|code6
            chk_reg(8'h74, 32'd0);                            // 引擎未跑

            // err1：src 未对齐
            dma_cfg(2'b00, DDR_SRC + 32'd2, BRM_A, 32'd4096);
            dma_go(2'b00);
            repeat (4) @(posedge clk);
            chk_reg_m(8'h70, 32'h0000_0014, 32'h0000_00F7);   // err|code1

            // err1：零长
            dma_cfg(2'b00, DDR_SRC, BRM_A, 32'd0);
            dma_go(2'b00);
            repeat (4) @(posedge clk);
            chk_reg_m(8'h70, 32'h0000_0014, 32'h0000_00F7);

            // err2：区域越界（dst 既不在 BRAM 窗口也不在 DDR nibble-4）
            dma_cfg(2'b00, DDR_SRC, 32'h0001_1000, 32'd4096);
            dma_go(2'b00);
            repeat (4) @(posedge clk);
            chk_reg_m(8'h70, 32'h0000_0024, 32'h0000_00F7);   // err|code2

            // err3：魔数页重叠（DDR 源基址落在 0x4000_0xxx）
            dma_cfg(2'b10, 32'h4000_0100, DDR_DST_A, 32'd4096);
            dma_go(2'b10);
            repeat (4) @(posedge clk);
            chk_reg_m(8'h70, 32'h0000_0034, 32'h0000_00F7);   // err|code3

            // err4：busy 中 GO；同时验证 busy 期间配置写入被忽略
            dma_prog(2'b10, DDR_SRC, DDR_DST_B, 32'd8192);
            dma_wr(8'h64, 32'hDEAD_BEEF);    // busy 中改 SRC —— 应被忽略
            dma_go(2'b01);                   // busy 中 GO —— 应报 err4
            // 注意：此处不能复用 dma_wait_done（err 位会提前触发终止判定），
            // 只轮询 done 位。
            done_seen = 1'b0;
            k = 0;
            while ((k < 200000) && !done_seen) begin
                dma_samp(8'h70);
                if (g_sampled[1]) done_seen = 1'b1;
                k = k + 1;
            end
            if (!done_seen) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: T1 busy-transfer never completed", $time);
            end
            // done 与 err/code4 并存（err 反映最近一次 GO 尝试，成功 GO 才清）
            chk_reg_m(8'h70, 32'h0000_0046, 32'h0000_00F7);
            chk_reg(8'h64, DDR_SRC);         // 配置确被忽略
            chk_bytes_done(32'd8192);
        end
    endtask

    //------------------------------------------------------------------------
    // T2：DDR -> BRAM 4KB
    //------------------------------------------------------------------------
    task t2_ddr_to_bram;
        begin
            $display("[DMA_TB] --- T2 DDR->BRAM 4KB ---");
            ddr_fill(DDR_SRC, 32'd65536, 32'd0);   // 一次填满 64KB，供后续各测试复用
            dma_prog(2'b00, DDR_SRC, BRM_A, 32'd4096);
            dma_wait_done(200000);
            chk_status_ok();
            chk_cycles_nonzero();
            chk_bytes_done(32'd4096);
            fb_check(BRM_A, 32'd4096, 32'd0);
            // 越界哨兵：区域前后各一字应保持复位值 0
            if (fb_ram[(BRM_A >> 2) - 1] !== 32'd0) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: T2 wrote below dst region", $time);
            end
            if (fb_ram[(BRM_A >> 2) + 1024] !== 32'd0) begin
                errors = errors + 1;
                $display("[DMA_TB %t] ERROR: T2 wrote above dst region", $time);
            end
        end
    endtask

    //------------------------------------------------------------------------
    // T3：BRAM -> DDR 4KB
    //------------------------------------------------------------------------
    task t3_bram_to_ddr;
        begin
            $display("[DMA_TB] --- T3 BRAM->DDR 4KB ---");
            fb_fill(BRM_B, 32'd4096, 32'h0000_00B3);
            dma_prog(2'b01, BRM_B, DDR_T3_DST, 32'd4096);
            dma_wait_done(200000);
            chk_status_ok();
            chk_cycles_nonzero();
            chk_bytes_done(32'd4096);
            ddr_check(DDR_T3_DST, 32'd4096, 32'h0000_00B3);
            fb_check(BRM_B, 32'd4096, 32'h0000_00B3);   // 源区不被破坏
        end
    endtask

    //------------------------------------------------------------------------
    // T4：DDR -> DDR 8KB
    //------------------------------------------------------------------------
    task t4_ddr_to_ddr;
        begin
            $display("[DMA_TB] --- T4 DDR->DDR 8KB ---");
            dma_prog(2'b10, DDR_SRC, DDR_DST_A, 32'd8192);
            dma_wait_done(300000);
            chk_status_ok();
            chk_cycles_nonzero();
            chk_bytes_done(32'd8192);
            ddr_check(DDR_DST_A, 32'd8192, 32'd0);
            ddr_check(DDR_SRC, 32'd8192, 32'd0);       // 源区不被破坏
        end
    endtask

    //------------------------------------------------------------------------
    // T5：并发——16KB DMA 大搬移 || CPU 毒读/涂鸦写/BRAM 混合流量
    // 外层 fork{工作; 杀手看门狗} join_any + disable fork 防挂死。
    //------------------------------------------------------------------------
    task t5_concurrency;
        integer k;
        begin
            $display("[DMA_TB] --- T5 concurrency 16KB DMA || CPU mixed traffic ---");
            ddr_fill(DDR_POISON, 32'd16384, 32'h0000_5000);
            fork : t5_root
                begin : t5_work
                    dma_prog(2'b00, DDR_SRC, BRM_C, 32'd16384);
                    dma_wait_done(400000);
                    chk_status_ok();
                    chk_bytes_done(32'd16384);
                    fb_check(BRM_C, 32'd16384, 32'd0);   // 内容 == SRC 图案
                end
                begin : t5_cpu
                    for (k = 0; k < 300; k = k + 1) begin
                        m1_read(DDR_POISON + k*4);
                        if (g_m1_rdata !== mk_pat(32'h0000_5000 + k)) begin
                            errors = errors + 1;
                            $display("[DMA_TB %t] ERROR: T5 poison[%0d] got=%08x want=%08x",
                                     $time, k, g_m1_rdata, mk_pat(32'h0000_5000 + k));
                        end
                        m1_write(DDR_SCRATCH + k*4, 32'hC0DE_0000 + k);
                        if ((k % 4) == 0) begin
                            m2_write(BRM_B + (k % 128)*4, 32'hA000_0000 + k);
                            m2_read(BRM_B + (k % 128)*4);
                            if (g_m2_rdata !== (32'hA000_0000 + k)) begin
                                errors = errors + 1;
                                $display("[DMA_TB %t] ERROR: T5 bram-mix[%0d] got=%08x",
                                         $time, k, g_m2_rdata);
                            end
                        end
                    end
                    // 涂鸦区抽查（步长 37，覆盖全段）
                    for (k = 0; k < 300; k = k + 37) begin
                        m1_read(DDR_SCRATCH + k*4);
                        if (g_m1_rdata !== (32'hC0DE_0000 + k)) begin
                            errors = errors + 1;
                            $display("[DMA_TB %t] ERROR: T5 scratch[%0d] got=%08x",
                                     $time, k, g_m1_rdata);
                        end
                    end
                end
                begin : t5_killer
                    repeat (600000) @(posedge clk);
                    errors = errors + 1;
                    $display("[DMA_TB] FATAL: T5 watchdog fired (work branch hung)");
                    disable t5_root;
                end
            join_any
            disable fork;
            // 汇合后：毒区应完好无损（DMA/CPU 均不得污染）
            ddr_check(DDR_POISON, 32'd16384, 32'h0000_5000);
        end
    endtask

    //------------------------------------------------------------------------
    // T6：传输中途复位恢复（64KB DDR->DDR）
    //------------------------------------------------------------------------
    task t6_reset_midway;
        begin
            $display("[DMA_TB] --- T6 reset midway (48KB DDR->DDR) ---");
            // 重填图案源区：恢复被 T5 毒区写入破坏的 SRC 尾部、抹除 T1/T3/T4 残留；
            // 目的改用专用区 DDR_T6_DST（[0x4001_4000,0x4001_FFFF]），与 SRC 跨度/
            // 毒区/涂鸦区均不重叠——此前 64KB DST_B 与 SRC 64KB 填充区间重叠 24KB，
            // 前向复制自我破坏源数据，校验期望本身不成立（测试设计缺陷，非 RTL 问题）。
            ddr_fill(DDR_SRC, 32'd65536, 32'd0);
            dma_prog(2'b10, DDR_SRC, DDR_T6_DST, 32'd49152);
            repeat (3000) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b0;
            repeat (5) @(posedge clk);
            @(negedge clk);
            rst_n = 1'b1;
            repeat (3) @(posedge clk);
            // 复位后全部寄存器归零（含 dir_q/src/dst/len）
            chk_reg(8'h60, 32'd0);
            chk_reg(8'h64, 32'd0);
            chk_reg(8'h68, 32'd0);
            chk_reg(8'h6C, 32'd0);
            chk_reg(8'h70, 32'd0);
            chk_reg(8'h74, 32'd0);
            chk_reg(8'h78, 32'd0);
            // 重编程重跑并全量校验
            dma_prog(2'b10, DDR_SRC, DDR_T6_DST, 32'd49152);
            dma_wait_done(600000);
            chk_status_ok();
            chk_bytes_done(32'd49152);
            ddr_check(DDR_T6_DST, 32'd49152, 32'd0);
        end
    endtask

    //------------------------------------------------------------------------
    // T7：背靠背传输 + 错误注入恢复
    //------------------------------------------------------------------------
    task t7_backtoback;
        begin
            $display("[DMA_TB] --- T7 back-to-back + error recovery ---");
            // a) 错误注入：len 非 4 倍数 -> err code 1
            dma_cfg(2'b00, DDR_SRC, BRM_A, 32'd4098);
            dma_go(2'b00);
            repeat (4) @(posedge clk);
            chk_reg_m(8'h70, 32'h0000_0014, 32'h0000_00F7);   // err|code1
            // b) 成功 GO 清除 err/done：正确配置跑一遍
            dma_prog(2'b00, DDR_SRC, BRM_A, 32'd4096);
            dma_wait_done(200000);
            chk_status_ok();                                   // done=1 err=0 code=0
            fb_check(BRM_A, 32'd4096, 32'd0);
            // c) 背靠背：参数保持，单拍 GO 再次启动（最小间隔）
            dma_go(2'b00);
            dma_wait_done(200000);
            chk_status_ok();
            chk_bytes_done(32'd4096);
            fb_check(BRM_A, 32'd4096, 32'd0);
        end
    endtask

    //------------------------------------------------------------------------
    // 主激励
    //------------------------------------------------------------------------
    initial begin
        rst_n = 1'b0;
        repeat (5) @(posedge clk);
        @(negedge clk);
        rst_n = 1'b1;
        repeat (3) @(posedge clk);

        $display("[DMA_TB] === P5 DMA unit test start ===");
        t1_errors();
        t2_ddr_to_bram();
        t3_bram_to_ddr();
        t4_ddr_to_ddr();
        t5_concurrency();
        t6_reset_midway();
        t7_backtoback();

        if (errors == 0)
            $display("[DMA_TB] RESULT: PASS (cycles=%0d)", cyc);
        else
            $display("[DMA_TB] RESULT: FAIL errors=%0d (cycles=%0d)", errors, cyc);
        $finish;
    end

endmodule
