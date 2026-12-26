//============================================================================
// tb_ddr_path.v - A2-3 DDR 数据通路单元测试（纯仿真，不依赖 Vivado/PS7）
//
// DUT：rv_ddr_slv（AXI4-Lite 从口 <-> AXI4 full 单笔 burst 主口）
//
// 验证内容：
//   1. 单笔读：AR 握手 -> 主口 AR 发出 -> 主口 R 返回 -> 从口 R 数据/响应正确
//   2. 单笔写：AW/W 握手 -> 主口 AW/W 发出 -> 主口 B 返回 -> 从口 B 响应正确
//   3. 背靠背多笔读写（交替），验证 FSM 无状态残留
//
// 时序说明（与 DUT FSM 对齐）：
//   从口 AR 握手后 ar_done 次拍置起，m_arvalid 再下一拍拉高（共 2 拍）；
//   主口 R 返回后 r_done 次拍 s_rvalid 拉高（共 2 拍）。
//   因此 stimulus 必须等握手完成再撤 valid，否则 FSM 会漏掉请求。
//============================================================================
`timescale 1ns/1ps

module tb_ddr_path;

    localparam CLK_PERIOD = 20;        // 50 MHz

    reg clk = 1'b0;
    reg rst_n = 1'b0;

    always #(CLK_PERIOD/2) clk = ~clk;

    //------------------------------------------------------------------------
    // 从口（SoC demux 侧，AXI4-Lite）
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
    // 主口（到转换器/HP0 侧，AXI4 full 单笔 burst）
    //------------------------------------------------------------------------
    wire [31:0] m_awaddr;
    wire        m_awvalid;
    reg         m_awready = 1'b0;
    wire [31:0] m_wdata;
    wire [3:0]  m_wstrb;
    wire        m_wvalid;
    reg         m_wready  = 1'b0;
    reg  [1:0]  m_bresp   = 2'b00;
    reg         m_bvalid  = 1'b0;
    wire        m_bready;
    wire [31:0] m_araddr;
    wire        m_arvalid;
    reg         m_arready = 1'b0;
    reg  [31:0] m_rdata   = 32'd0;
    reg  [1:0]  m_rresp   = 2'b00;
    reg         m_rvalid  = 1'b0;
    wire        m_rready;

    //------------------------------------------------------------------------
    // DUT
    //------------------------------------------------------------------------
    rv_ddr_slv dut (
        .clk       (clk),
        .rst_n     (rst_n),
        .s_awaddr  (s_awaddr),
        .s_awvalid (s_awvalid),
        .s_awready (s_awready),
        .s_wdata   (s_wdata),
        .s_wstrb   (s_wstrb),
        .s_wvalid  (s_wvalid),
        .s_wready  (s_wready),
        .s_bresp   (s_bresp),
        .s_bvalid  (s_bvalid),
        .s_bready  (s_bready),
        .s_araddr  (s_araddr),
        .s_arvalid (s_arvalid),
        .s_arready (s_arready),
        .s_rdata   (s_rdata),
        .s_rresp   (s_rresp),
        .s_rvalid  (s_rvalid),
        .s_rready  (s_rready),
        .m_awaddr  (m_awaddr),
        .m_awvalid (m_awvalid),
        .m_awready (m_awready),
        .m_wdata   (m_wdata),
        .m_wstrb   (m_wstrb),
        .m_wvalid  (m_wvalid),
        .m_wready  (m_wready),
        .m_bresp   (m_bresp),
        .m_bvalid  (m_bvalid),
        .m_bready  (m_bready),
        .m_araddr  (m_araddr),
        .m_arvalid (m_arvalid),
        .m_arready (m_arready),
        .m_rdata   (m_rdata),
        .m_rresp   (m_rresp),
        .m_rvalid  (m_rvalid),
        .m_rready  (m_rready)
    );

    //------------------------------------------------------------------------
    // 结果统计
    //------------------------------------------------------------------------
    integer errors = 0;
    integer cyc = 0;

    always @(posedge clk) cyc = cyc + 1;

    //------------------------------------------------------------------------
    // 主口行为模型：常 ready；AW+W 到齐延迟 2 拍回 B；AR 到延迟 3 拍回 R
    // （模拟转换器 + HP0 的真实延迟）
    //------------------------------------------------------------------------
    reg m_awseen = 1'b0;
    reg m_wseen  = 1'b0;
    reg m_arseen = 1'b0;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            m_awready <= 1'b1;
            m_wready  <= 1'b1;
            m_arready <= 1'b1;
            m_bvalid  <= 1'b0;
            m_rvalid  <= 1'b0;
            m_awseen  <= 1'b0;
            m_wseen   <= 1'b0;
            m_arseen  <= 1'b0;
        end else begin
            // 写响应：AW+W 都到齐后延迟 2 拍回 B
            if (m_awvalid && m_awready) m_awseen <= 1'b1;
            if (m_wvalid  && m_wready)  m_wseen  <= 1'b1;
            if (m_awseen && m_wseen && !m_bvalid) begin
                m_bvalid <= 1'b1;
                m_bresp  <= 2'b00;
            end
            if (m_bvalid && m_bready) begin
                m_bvalid <= 1'b0;
                m_awseen <= 1'b0;
                m_wseen  <= 1'b0;
            end
            // 读响应：AR 到后延迟 3 拍回 R
            if (m_arvalid && m_arready) m_arseen <= 1'b1;
            if (m_arseen && !m_rvalid) begin
                m_rvalid <= 1'b1;
                m_rdata  <= 32'hCAFE_F00D;
                m_rresp  <= 2'b00;
            end
            if (m_rvalid && m_rready) begin
                m_rvalid <= 1'b0;
                m_arseen <= 1'b0;
            end
        end
    end

    //------------------------------------------------------------------------
    // stimulus 任务：从口单笔读 / 单笔写
    //
    // 时序约定（与修复后 FSM 对齐）：
    //   * rready/bready 在发请求前拉高（FSM 清零条件 r_sent&&s_rready 要求
    //     ready 在 valid 拉高时就绪，否则 r_sent 置位同拍即被消费，数据可能丢失）
    //   * 等 R/B 返回后检查数据，再拉低 ready，留 2 拍间隔给 FSM 清零
    //------------------------------------------------------------------------
    task s_read(input [31:0] addr);
        begin
            @(posedge clk);
            s_rready  <= 1'b1;
            s_arvalid <= 1'b1;
            s_araddr  <= addr;
            // 等从口握手完成（s_arready 拉高且 valid 同拍）
            wait (s_arvalid && s_arready);
            @(posedge clk);
            s_arvalid <= 1'b0;
            // 等从口 R 返回
            wait (s_rvalid);
            @(posedge clk);
            if (s_rdata !== 32'hCAFE_F00D) begin
                errors = errors + 1;
                $display("[DDR_TB FAIL cyc %0d] read %08x rdata=%08x", cyc, addr, s_rdata);
            end
            if (s_rresp !== 2'b00) begin
                errors = errors + 1;
                $display("[DDR_TB FAIL cyc %0d] read %08x rresp=%b", cyc, addr, s_rresp);
            end
            s_rready <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    task s_write(input [31:0] addr, input [31:0] data);
        begin
            @(posedge clk);
            s_bready  <= 1'b1;   // 先拉高 bready，再发 AW/W
            s_awvalid <= 1'b1;
            s_awaddr  <= addr;
            s_wvalid  <= 1'b1;
            s_wdata   <= data;
            // 等 AW/W 握手完成
            wait (s_awvalid && s_awready && s_wvalid && s_wready);
            @(posedge clk);
            s_awvalid <= 1'b0;
            s_wvalid  <= 1'b0;
            // 等从口 B 返回
            wait (s_bvalid);
            @(posedge clk);
            if (s_bresp !== 2'b00) begin
                errors = errors + 1;
                $display("[DDR_TB FAIL cyc %0d] write %08x bresp=%b", cyc, addr, s_bresp);
            end
            s_bready <= 1'b0;
            repeat (2) @(posedge clk);
        end
    endtask

    //------------------------------------------------------------------------
    // 测试序列
    //------------------------------------------------------------------------
    // FSM 状态监视：每 20 拍打印一次 DUT 内部关键信号
    always @(posedge clk) begin
        if (rst_n && (cyc % 20 == 0)) begin
            $display("[TBDBG cyc %0d] s: arval=%b arready=%b rval=%b rrdy=%b | m: arval=%b arready=%b rval=%b rrdy=%b | dut: ar_done=%b r_done=%b r_sent=%b",
                     cyc, s_arvalid, s_arready, s_rvalid, s_rready,
                     m_arvalid, m_arready, m_rvalid, m_rready,
                     dut.ar_done, dut.r_done, dut.r_sent);
        end
    end

    initial begin
        // 复位
        repeat (5) @(posedge clk);
        rst_n = 1'b1;
        repeat (3) @(posedge clk);

        s_rready <= 1'b1;   // 常备读就绪
        $display("[TBDBG] 复位完成，进入 T1 读 0x4000_0000");

        //--------------------------------------------------------------------
        // T1：单笔读 0x4000_0000
        //--------------------------------------------------------------------
        s_read(32'h4000_0000);

        //--------------------------------------------------------------------
        // T2：单笔写 0x4000_0020
        //--------------------------------------------------------------------
        s_write(32'h4000_0020, 32'hDEAD_BEEF);

        //--------------------------------------------------------------------
        // T3：背靠背 读-写-读（验证 FSM 无状态残留）
        //--------------------------------------------------------------------
        s_read (32'h4000_1000);
        s_write(32'h4000_2000, 32'h1234_5678);
        s_read (32'h4000_3000);

        //--------------------------------------------------------------------
        // 结果
        //--------------------------------------------------------------------
        if (errors == 0)
            $display("==== DDR_TB RESULT: PASS (cycles=%0d) ====", cyc);
        else
            $display("==== DDR_TB RESULT: FAIL (%0d errors, cycles=%0d) ====", errors, cyc);
        $finish;
    end

    //------------------------------------------------------------------------
    // 超时保护
    //------------------------------------------------------------------------
    initial begin
        #200000;
        $display("==== DDR_TB RESULT: TIMEOUT ====");
        $finish;
    end

endmodule