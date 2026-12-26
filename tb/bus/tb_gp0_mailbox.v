//============================================================================
// tb_gp0_mailbox.v - rv_gp0_mailbox 双侧协议单元测试（纯仿真，不依赖 Vivado/PS7）
//
// DUT：rv_gp0_mailbox（核侧 s_* / GP0 侧 g_* 双 AXI4-Lite 从口，共享 8 寄存器
//      + 硬件自由运行心跳；C0.5 起 GP0 侧基址 0x4000_0000 已在 BD 正式分配）
//
// 验证内容：
//   T1 复位值与心跳活性：复位后寄存器为 0；heartbeat 每 clk +1，双侧可读且递增
//   T2 MB_ID：两侧读 0x18 均返回 0x4D423100（通路真实性自检）
//   T3 PS->PL 消息流闭环：GP0 写 CMD/PAYLOAD 后 SEQ_W++（序号最后发布），
//      核侧读回一致；核写 STATUS/PAYLOAD/SEQ_R++ 响应，GP0 读回一致；
//      第二条消息验证序号递增语义
//   T4 跨侧写 DECERR：GP0 写核属主寄存器(0x0C/0x10)、核写 GP0 属主寄存器
//      (0x00/0x04) -> bresp=2'b11 且寄存器保持原值
//   T5 越界访问 DECERR：偏移 >=0x20 的读/写（两侧）-> resp=2'b11，且不破坏寄存器
//   T6 字节选通部分写：merge_bytes 语义（strb=0011/1100/0000/0001 逐位验证）
//   T7 双侧并发：fork/join——GP0 连续发布 3 条消息的同时核侧轮询 SEQ_W 并响应，
//      验证双 FSM 独立运行与共享寄存器一致性（含轮询超时保护）
//   T8 别名软观察：译码仅用低 8 位（头部文档化行为），0x100 别名回 0x00，
//      判 OKAY 但不校验数据；若未来收紧译码此用例应转为 conscious FAIL
//   协议级断言由 axi_lite_checker x2 提供（违例以 [MB_S]/[MB_G] $error 呈现，
//   回归分析时除 MB_TB RESULT 外还须 grep "$error"）
//
// 时序说明（与 rv_mb_port FSM 对齐，勿照搬 tb_ddr_path 的合并等待）：
//   * awready(IDLE)/wready(S_WR) 互斥不同拍 => AW/W/B 必须三段分别 wait
//   * bresp/rresp 为组合输出、离开 S_WB/S_RR 即归 0 => 在 wait(bvalid/rvalid)
//     触发后立刻阻塞采样，再等消费沿；不可沿后再读（竞态）
//   * bready/rready 在发请求前预拉高，收完响应拉低，留 2 拍给 FSM 回 IDLE
//   * 复位用显式负脉冲（异步复位块由 negedge rst_n 触发）
//============================================================================
`timescale 1ns/1ps

module tb_gp0_mailbox;

    localparam CLK_PERIOD = 20;        // 50 MHz

    reg clk = 1'b0;
    reg rst_n = 1'b1;
    always #(CLK_PERIOD/2) clk = ~clk;

    integer errors = 0;
    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    //------------------------------------------------------------------------
    // 偏移与常量（镜像 RTL localparam）
    //------------------------------------------------------------------------
    localparam [7:0]  O_PS_SEQ_W   = 8'h00;
    localparam [7:0]  O_PS_CMD     = 8'h04;
    localparam [7:0]  O_PS_PAYLOAD = 8'h08;
    localparam [7:0]  O_PL_STATUS  = 8'h0C;
    localparam [7:0]  O_PL_SEQ_R   = 8'h10;
    localparam [7:0]  O_PL_PAYLOAD = 8'h14;
    localparam [7:0]  O_MB_ID      = 8'h18;
    localparam [7:0]  O_HEARTBEAT  = 8'h1C;
    localparam [31:0] MB_ID_VALUE  = 32'h4D42_3100;

    localparam [31:0] MB_S_BASE = 32'hF010_0000;   // 核侧窗口（demux idx6）
    localparam [31:0] MB_G_BASE = 32'h4000_0000;   // GP0 侧（BD 已分配段基址）

    //------------------------------------------------------------------------
    // 核侧信号（AXI4-Lite 从机）
    //------------------------------------------------------------------------
    reg         s_awvalid = 1'b0;
    reg  [31:0] s_awaddr  = 32'd0;
    wire        s_awready;
    reg         s_wvalid  = 1'b0;
    reg  [31:0] s_wdata   = 32'd0;
    reg  [3:0]  s_wstrb   = 4'b1111;
    wire        s_wready;
    wire [1:0]  s_bresp;
    wire        s_bvalid;
    reg         s_bready  = 1'b0;
    reg         s_arvalid = 1'b0;
    reg  [31:0] s_araddr  = 32'd0;
    wire        s_arready;
    wire [31:0] s_rdata;
    wire [1:0]  s_rresp;
    wire        s_rvalid;
    reg         s_rready  = 1'b0;

    //------------------------------------------------------------------------
    // GP0 侧信号（转换器 MI=AXI4LITE 直连，结构相同）
    //------------------------------------------------------------------------
    reg         g_awvalid = 1'b0;
    reg  [31:0] g_awaddr  = 32'd0;
    wire        g_awready;
    reg         g_wvalid  = 1'b0;
    reg  [31:0] g_wdata   = 32'd0;
    reg  [3:0]  g_wstrb   = 4'b1111;
    wire        g_wready;
    wire [1:0]  g_bresp;
    wire        g_bvalid;
    reg         g_bready  = 1'b0;
    reg         g_arvalid = 1'b0;
    reg  [31:0] g_araddr  = 32'd0;
    wire        g_arready;
    wire [31:0] g_rdata;
    wire [1:0]  g_rresp;
    wire        g_rvalid;
    reg         g_rready  = 1'b0;

    //------------------------------------------------------------------------
    // DUT
    //------------------------------------------------------------------------
    rv_gp0_mailbox u_dut (
        .clk         (clk),
        .rst_n       (rst_n),
        // 核侧
        .s_awaddr    (s_awaddr),
        .s_awvalid   (s_awvalid),
        .s_awready   (s_awready),
        .s_wdata     (s_wdata),
        .s_wstrb     (s_wstrb),
        .s_wvalid    (s_wvalid),
        .s_wready    (s_wready),
        .s_bresp     (s_bresp),
        .s_bvalid    (s_bvalid),
        .s_bready    (s_bready),
        .s_araddr    (s_araddr),
        .s_arvalid   (s_arvalid),
        .s_arready   (s_arready),
        .s_rdata     (s_rdata),
        .s_rresp     (s_rresp),
        .s_rvalid    (s_rvalid),
        .s_rready    (s_rready),
        // GP0 侧
        .g_awaddr    (g_awaddr),
        .g_awvalid   (g_awvalid),
        .g_awready   (g_awready),
        .g_wdata     (g_wdata),
        .g_wstrb     (g_wstrb),
        .g_wvalid    (g_wvalid),
        .g_wready    (g_wready),
        .g_bresp     (g_bresp),
        .g_bvalid    (g_bvalid),
        .g_bready    (g_bready),
        .g_araddr    (g_araddr),
        .g_arvalid   (g_arvalid),
        .g_arready   (g_arready),
        .g_rdata     (g_rdata),
        .g_rresp     (g_rresp),
        .g_rvalid    (g_rvalid),
        .g_rready    (g_rready)
    );

    //------------------------------------------------------------------------
    // 协议检查器（每侧一份；违例经 $error 输出 [MB_S]/[MB_G] 标签）
    //------------------------------------------------------------------------
    axi_lite_checker #(.NAME("MB_S")) u_chk_s (
        .clk(clk), .rst_n(rst_n),
        .awaddr(s_awaddr), .awvalid(s_awvalid), .awready(s_awready),
        .wdata(s_wdata), .wstrb(s_wstrb), .wvalid(s_wvalid), .wready(s_wready),
        .bresp(s_bresp), .bvalid(s_bvalid), .bready(s_bready),
        .araddr(s_araddr), .arvalid(s_arvalid), .arready(s_arready),
        .rdata(s_rdata), .rresp(s_rresp), .rvalid(s_rvalid), .rready(s_rready)
    );

    axi_lite_checker #(.NAME("MB_G")) u_chk_g (
        .clk(clk), .rst_n(rst_n),
        .awaddr(g_awaddr), .awvalid(g_awvalid), .awready(g_awready),
        .wdata(g_wdata), .wstrb(g_wstrb), .wvalid(g_wvalid), .wready(g_wready),
        .bresp(g_bresp), .bvalid(g_bvalid), .bready(g_bready),
        .araddr(g_araddr), .arvalid(g_arvalid), .arready(g_arready),
        .rdata(g_rdata), .rresp(g_rresp), .rvalid(g_rvalid), .rready(g_rready)
    );

    //------------------------------------------------------------------------
    // stimulus 任务：三段握手（AW->W->B / AR->R），响应沿前采样防竞态
    //------------------------------------------------------------------------
    task mb_s_write(input [31:0] addr, input [31:0] data, input [3:0] strb,
                    input [1:0] exp_resp, input [8*24:1] lbl);
        reg [1:0] got;
        begin
            @(posedge clk);
            s_bready  <= 1'b1;          // 预拉高 bready
            s_awvalid <= 1'b1;
            s_awaddr  <= addr;
            s_wvalid  <= 1'b1;
            s_wdata   <= data;
            s_wstrb   <= strb;
            // AW 握手（IDLE 拍）
            wait (s_awvalid && s_awready);
            @(posedge clk);
            s_awvalid <= 1'b0;
            // W 握手（S_WR 拍；wready 与 awready 互斥，不可合并等待）
            wait (s_wvalid && s_wready);
            @(posedge clk);
            s_wvalid <= 1'b0;
            // B 响应：wait 触发后立刻采样（组合 resp 随状态离开即落 0）
            wait (s_bvalid);
            got = s_bresp;
            @(posedge clk);             // 消费沿（bready 已就绪）
            s_bready <= 1'b0;
            if (got !== exp_resp) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] %0s: s_write %08x bresp=%b exp=%b",
                         cyc, lbl, addr, got, exp_resp);
            end
            repeat (2) @(posedge clk);  // FSM 回 IDLE 间隔
        end
    endtask

    task mb_g_write(input [31:0] addr, input [31:0] data, input [3:0] strb,
                    input [1:0] exp_resp, input [8*24:1] lbl);
        reg [1:0] got;
        begin
            @(posedge clk);
            g_bready  <= 1'b1;
            g_awvalid <= 1'b1;
            g_awaddr  <= addr;
            g_wvalid  <= 1'b1;
            g_wdata   <= data;
            g_wstrb   <= strb;
            wait (g_awvalid && g_awready);
            @(posedge clk);
            g_awvalid <= 1'b0;
            wait (g_wvalid && g_wready);
            @(posedge clk);
            g_wvalid <= 1'b0;
            wait (g_bvalid);
            got = g_bresp;
            @(posedge clk);
            g_bready <= 1'b0;
            if (got !== exp_resp) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] %0s: g_write %08x bresp=%b exp=%b",
                         cyc, lbl, addr, got, exp_resp);
            end
            repeat (2) @(posedge clk);
        end
    endtask

    task mb_s_read(input [31:0] addr, input chk_data, input [31:0] exp_data,
                   input [1:0] exp_resp, input [8*24:1] lbl, output [31:0] rdata);
        reg [31:0] got_d;
        reg [1:0]  got_r;
        begin
            @(posedge clk);
            s_rready  <= 1'b1;          // 预拉高 rready
            s_arvalid <= 1'b1;
            s_araddr  <= addr;
            // AR 握手（IDLE 拍）
            wait (s_arvalid && s_arready);
            @(posedge clk);
            s_arvalid <= 1'b0;
            // R 响应：进入 S_RR 后立刻采样（rdata/rresp 组合稳定）
            wait (s_rvalid);
            got_d = s_rdata;
            got_r = s_rresp;
            @(posedge clk);             // 消费沿
            s_rready <= 1'b0;
            rdata = got_d;
            if (got_r !== exp_resp) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] %0s: s_read %08x rresp=%b exp=%b",
                         cyc, lbl, addr, got_r, exp_resp);
            end
            if (chk_data && (got_d !== exp_data)) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] %0s: s_read %08x rdata=%08x exp=%08x",
                         cyc, lbl, addr, got_d, exp_data);
            end
            repeat (2) @(posedge clk);
        end
    endtask

    task mb_g_read(input [31:0] addr, input chk_data, input [31:0] exp_data,
                   input [1:0] exp_resp, input [8*24:1] lbl, output [31:0] rdata);
        reg [31:0] got_d;
        reg [1:0]  got_r;
        begin
            @(posedge clk);
            g_rready  <= 1'b1;
            g_arvalid <= 1'b1;
            g_araddr  <= addr;
            wait (g_arvalid && g_arready);
            @(posedge clk);
            g_arvalid <= 1'b0;
            wait (g_rvalid);
            got_d = g_rdata;
            got_r = g_rresp;
            @(posedge clk);
            g_rready <= 1'b0;
            rdata = got_d;
            if (got_r !== exp_resp) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] %0s: g_read %08x rresp=%b exp=%b",
                         cyc, lbl, addr, got_r, exp_resp);
            end
            if (chk_data && (got_d !== exp_data)) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] %0s: g_read %08x rdata=%08x exp=%08x",
                         cyc, lbl, addr, got_d, exp_data);
            end
            repeat (2) @(posedge clk);
        end
    endtask

    //------------------------------------------------------------------------
    // 测试序列
    //------------------------------------------------------------------------
    initial begin : main_seq
        reg [31:0] rd;

        // 复位：显式负脉冲触发异步复位块
        #2 rst_n = 1'b0;
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (3) @(posedge clk);

        //------------------------------------------------------------------
        // T1 复位值与心跳活性
        //------------------------------------------------------------------
        mb_g_read(MB_G_BASE + O_PS_SEQ_W,  1, 32'd0, 2'b00, "T1-rst-seq",   rd);
        mb_s_read(MB_S_BASE + O_PL_STATUS, 1, 32'd0, 2'b00, "T1-rst-stat",  rd);
        begin : t1_hb
            reg [31:0] h1, h2;
            mb_g_read(MB_G_BASE + O_HEARTBEAT, 0, 32'd0, 2'b00, "T1-hb-g1", h1);
            if (h1 === 32'd0) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] T1: heartbeat still 0 after reset release", cyc);
            end
            repeat (50) @(posedge clk);
            mb_s_read(MB_S_BASE + O_HEARTBEAT, 0, 32'd0, 2'b00, "T1-hb-s2", h2);
            if (h2 <= h1) begin
                errors = errors + 1;
                $display("[MB_TB FAIL cyc %0d] T1: heartbeat not advancing h1=%08x h2=%08x",
                         cyc, h1, h2);
            end
        end

        //------------------------------------------------------------------
        // T2 MB_ID 双侧可读（通路真实性自检）
        //------------------------------------------------------------------
        mb_s_read(MB_S_BASE + O_MB_ID, 1, MB_ID_VALUE, 2'b00, "T2-s-id", rd);
        mb_g_read(MB_G_BASE + O_MB_ID, 1, MB_ID_VALUE, 2'b00, "T2-g-id", rd);

        //------------------------------------------------------------------
        // T3 PS->PL 消息流闭环（含第二条消息序号递增）
        //------------------------------------------------------------------
        mb_g_write(MB_G_BASE + O_PS_CMD,     32'hA5A5_0001, 4'hF, 2'b00, "T3-cmd");
        mb_g_write(MB_G_BASE + O_PS_PAYLOAD, 32'hDEAD_BEEF, 4'hF, 2'b00, "T3-pay");
        mb_g_write(MB_G_BASE + O_PS_SEQ_W,   32'd1,         4'hF, 2'b00, "T3-seq");
        mb_s_read(MB_S_BASE + O_PS_SEQ_W,   1, 32'd1,          2'b00, "T3-s-seq",   rd);
        mb_s_read(MB_S_BASE + O_PS_CMD,     1, 32'hA5A5_0001,  2'b00, "T3-s-cmd",   rd);
        mb_s_read(MB_S_BASE + O_PS_PAYLOAD, 1, 32'hDEAD_BEEF,  2'b00, "T3-s-pay",   rd);
        // 核侧响应三件套
        mb_s_write(MB_S_BASE + O_PL_STATUS,  32'h0000_0001, 4'hF, 2'b00, "T3-busy");
        mb_s_write(MB_S_BASE + O_PL_PAYLOAD, 32'h0000_C0DE, 4'hF, 2'b00, "T3-resp");
        mb_s_write(MB_S_BASE + O_PL_SEQ_R,   32'd1,         4'hF, 2'b00, "T3-rseq");
        mb_g_read(MB_G_BASE + O_PL_STATUS,  1, 32'h0000_0001, 2'b00, "T3-g-stat", rd);
        mb_g_read(MB_G_BASE + O_PL_PAYLOAD, 1, 32'h0000_C0DE, 2'b00, "T3-g-pay",  rd);
        mb_g_read(MB_G_BASE + O_PL_SEQ_R,   1, 32'd1,         2'b00, "T3-g-rseq", rd);
        // 第二条消息：序号/命令/参数更新
        mb_g_write(MB_G_BASE + O_PS_CMD,     32'h5A5A_0002, 4'hF, 2'b00, "T3b-cmd");
        mb_g_write(MB_G_BASE + O_PS_PAYLOAD, 32'h0000_1234, 4'hF, 2'b00, "T3b-pay");
        mb_g_write(MB_G_BASE + O_PS_SEQ_W,   32'd2,         4'hF, 2'b00, "T3b-seq");
        mb_s_read(MB_S_BASE + O_PS_SEQ_W,   1, 32'd2,         2'b00, "T3b-s-seq", rd);
        mb_s_read(MB_S_BASE + O_PS_CMD,     1, 32'h5A5A_0002, 2'b00, "T3b-s-cmd", rd);

        //------------------------------------------------------------------
        // T4 跨侧写 DECERR 且寄存器不更新
        //------------------------------------------------------------------
        mb_g_write(MB_G_BASE + O_PL_STATUS, 32'hFFFF_FFFF, 4'hF, 2'b11, "T4-g-w-stat");
        mb_g_write(MB_G_BASE + O_PL_SEQ_R,  32'hFFFF_FFFF, 4'hF, 2'b11, "T4-g-w-rseq");
        mb_s_write(MB_S_BASE + O_PS_CMD,    32'hFFFF_FFFF, 4'hF, 2'b11, "T4-s-w-cmd");
        mb_s_write(MB_S_BASE + O_PS_SEQ_W,  32'hFFFF_FFFF, 4'hF, 2'b11, "T4-s-w-seq");
        // 原值完整性（合法属主侧读回）
        mb_g_read(MB_G_BASE + O_PL_STATUS, 1, 32'h0000_0001, 2'b00, "T4-stat-intact", rd);
        mb_g_read(MB_G_BASE + O_PL_SEQ_R,  1, 32'd1,         2'b00, "T4-rseq-intact", rd);
        mb_g_read(MB_G_BASE + O_PS_CMD,    1, 32'h5A5A_0002, 2'b00, "T4-cmd-intact",  rd);
        mb_g_read(MB_G_BASE + O_PS_SEQ_W,  1, 32'd2,         2'b00, "T4-seq-intact",  rd);

        //------------------------------------------------------------------
        // T5 越界访问 DECERR（两侧读写），且不破坏寄存器
        //------------------------------------------------------------------
        mb_s_read (MB_S_BASE + 32'h20, 0, 32'd0, 2'b11, "T5-s-r-oob", rd);
        mb_g_read (MB_G_BASE + 32'hFC, 0, 32'd0, 2'b11, "T5-g-r-oob", rd);
        mb_s_write(MB_S_BASE + 32'h24, 32'hAAAA_5555, 4'hF, 2'b11, "T5-s-w-oob");
        mb_g_write(MB_G_BASE + 32'h30, 32'hAAAA_5555, 4'hF, 2'b11, "T5-g-w-oob");
        mb_s_read(MB_S_BASE + O_MB_ID, 1, MB_ID_VALUE, 2'b00, "T5-id-intact", rd);

        //------------------------------------------------------------------
        // T6 字节选通部分写（merge_bytes 语义，双侧属主寄存器各验一轮）
        //------------------------------------------------------------------
        mb_s_write(MB_S_BASE + O_PL_PAYLOAD, 32'hAAAA_BBBB, 4'hF,    2'b00, "T6-pre");
        mb_s_write(MB_S_BASE + O_PL_PAYLOAD, 32'h1234_5678, 4'b0011, 2'b00, "T6-lo");
        mb_s_read (MB_S_BASE + O_PL_PAYLOAD, 1, 32'hAAAA_5678, 2'b00, "T6-lo-chk", rd);
        mb_s_write(MB_S_BASE + O_PL_PAYLOAD, 32'h9ABC_DEF0, 4'b1100, 2'b00, "T6-hi");
        mb_s_read (MB_S_BASE + O_PL_PAYLOAD, 1, 32'h9ABC_5678, 2'b00, "T6-hi-chk", rd);
        mb_s_write(MB_S_BASE + O_PL_PAYLOAD, 32'hFFFF_FFFF, 4'b0000, 2'b00, "T6-none");
        mb_s_read (MB_S_BASE + O_PL_PAYLOAD, 1, 32'h9ABC_5678, 2'b00, "T6-none-chk", rd);
        // GP0 属主寄存器：单字节选通 + 跨侧读回
        mb_g_write(MB_G_BASE + O_PS_PAYLOAD, 32'h0F0F_0F0F, 4'hF,    2'b00, "T6-g-pre");
        mb_g_write(MB_G_BASE + O_PS_PAYLOAD, 32'hA0B0_C0D0, 4'b0001, 2'b00, "T6-g-b0");
        mb_s_read (MB_S_BASE + O_PS_PAYLOAD, 1, 32'h0F0F_0FD0, 2'b00, "T6-g-chk", rd);

        //------------------------------------------------------------------
        // T7 双侧并发：GP0 发布 3 条消息 || 核侧轮询并响应（fork/join）
        //     序号延续 T3b 的 2 -> 3,4,5；PL_SEQ_R 延续 1 -> 2,3,4
        //------------------------------------------------------------------
        fork
            begin : t7_ps
                integer i;
                integer spins2;
                reg [31:0] ack_seq;
                for (i = 1; i <= 3; i = i + 1) begin
                    if (i > 1) begin
                        // 握手互锁：等核侧对上一轮的确认（PL_SEQ_R == i）后再
                        // 发布下一轮，防止生产者在消费者读取 CMD/PAYLOAD 之前
                        // 覆盖它们（TOCTOU）。与 C2 规划的分页握手语义一致。
                        spins2 = 0;
                        ack_seq = 32'd0;
                        while ((ack_seq !== i) && (spins2 < 500)) begin
                            mb_g_read(MB_G_BASE + O_PL_SEQ_R, 0, 32'd0, 2'b00,
                                      "T7-ack", ack_seq);
                            spins2 = spins2 + 1;
                        end
                        if (ack_seq !== i) begin
                            errors = errors + 1;
                            $display("[MB_TB FAIL cyc %0d] T7: ps ack timeout seq_r=%08x exp=%08x",
                                     cyc, ack_seq, i);
                        end
                    end
                    mb_g_write(MB_G_BASE + O_PS_CMD,     32'hC0DE_0000 + i * 32'd1,
                               4'hF, 2'b00, "T7-cmd");
                    mb_g_write(MB_G_BASE + O_PS_PAYLOAD, 32'h7000_0000 + i * 32'd1,
                               4'hF, 2'b00, "T7-pay");
                    mb_g_write(MB_G_BASE + O_PS_SEQ_W,   32'd2 + i * 32'd1,
                               4'hF, 2'b00, "T7-seq");
                end
            end
            begin : t7_pl
                integer i;
                integer spins;
                reg [31:0] seen_seq, seen_cmd, seen_pay;
                for (i = 1; i <= 3; i = i + 1) begin
                    spins = 0;
                    seen_seq = 32'd0;
                    while ((seen_seq !== (32'd2 + i * 32'd1)) && (spins < 200)) begin
                        mb_s_read(MB_S_BASE + O_PS_SEQ_W, 0, 32'd0, 2'b00,
                                  "T7-poll", seen_seq);
                        spins = spins + 1;
                    end
                    if (seen_seq !== (32'd2 + i * 32'd1)) begin
                        errors = errors + 1;
                        $display("[MB_TB FAIL cyc %0d] T7: poll timeout seq=%08x exp=%08x",
                                 cyc, seen_seq, 32'd2 + i * 32'd1);
                    end else begin
                        mb_s_read(MB_S_BASE + O_PS_CMD, 1, 32'hC0DE_0000 + i * 32'd1,
                                  2'b00, "T7-s-cmd", seen_cmd);
                        mb_s_read(MB_S_BASE + O_PS_PAYLOAD, 1, 32'h7000_0000 + i * 32'd1,
                                  2'b00, "T7-s-pay", seen_pay);
                        // 核侧响应：status=done、payload=echo、seq_r++
                        mb_s_write(MB_S_BASE + O_PL_STATUS,  32'd0, 4'hF, 2'b00, "T7-done");
                        mb_s_write(MB_S_BASE + O_PL_PAYLOAD, seen_pay, 4'hF, 2'b00, "T7-echo");
                        mb_s_write(MB_S_BASE + O_PL_SEQ_R,   32'd1 + i * 32'd1, 4'hF, 2'b00, "T7-rseq");
                    end
                end
            end
        join

        // 并发结束后：GP0 侧核验响应汇总与最后一条消息
        mb_g_read(MB_G_BASE + O_PL_SEQ_R,   1, 32'd4,          2'b00, "T7-g-rseq", rd);
        mb_g_read(MB_G_BASE + O_PL_PAYLOAD, 1, 32'h7000_0003,  2'b00, "T7-g-pay",  rd);
        mb_g_read(MB_G_BASE + O_PL_STATUS,  1, 32'd0,          2'b00, "T7-g-stat", rd);
        mb_g_read(MB_G_BASE + O_PS_SEQ_W,   1, 32'd5,          2'b00, "T7-g-seq",  rd);
        mb_g_read(MB_G_BASE + O_PS_CMD,     1, 32'hC0DE_0003,  2'b00, "T7-g-cmd",  rd);

        //------------------------------------------------------------------
        // T8 别名软观察：译码仅用低 8 位，0x100 别名回 0x00（判 OKAY）
        //------------------------------------------------------------------
        mb_g_read(MB_G_BASE + 32'h100, 0, 32'd0, 2'b00, "T8-alias", rd);
        $display("[MB_TB INFO cyc %0d] alias read @0x40000100 -> %08x (decode uses low 8 bits only)",
                 cyc, rd);

        //------------------------------------------------------------------
        // 结果
        //------------------------------------------------------------------
        if (errors == 0)
            $display("==== MB_TB RESULT: PASS (cycles=%0d) ====", cyc);
        else
            $display("==== MB_TB RESULT: FAIL (%0d errors, cycles=%0d) ====", errors, cyc);
        $finish;
    end

    //------------------------------------------------------------------------
    // 超时保护（正常序列远小于此预算；触发即 FAIL 语义）
    //------------------------------------------------------------------------
    initial begin
        #500000;
        $display("==== MB_TB RESULT: TIMEOUT ====");
        $finish;
    end

endmodule