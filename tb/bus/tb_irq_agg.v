//============================================================================
// tb_irq_agg.v - rv_irq_agg 中断聚合器单元测试（纯仿真，不依赖 Vivado/PS7）
//
// DUT：rv_irq_agg #(N_SRC=8)，AXI4-Lite 从口 + 8 事件脉冲输入
//
// 验证内容：
//   T1 复位值与 ID：PENDING=0 / ENABLE=0 / ID=0x49414731 / 保留偏移读 0；
//      irq_out=0；无挂起时写 PENDING 无效（W1C 只清置位）
//   T2 脉冲置位 + W1C：单源脉冲 -> pending 置位；写 0 不清；写 1 清；
//      字节选通 lane 掩码（未选通 lane 不参与清除）
//   T3 使能门控与 irq_out 电平语义：pending&enable 非零 -> irq_out=1；
//      清完全部使能源 -> 0；被 enable 屏蔽保持 0；解除屏蔽立即拉高
//   T4 多源同拍：5 源同时脉冲 -> pending=0x1F
//   T5 背靠背不丢：同源连续两拍单脉冲粘滞保持；交替双源各自锁存
//   T6 保留偏移 0xC：读写均 OKAY、读数据 0、写不破坏寄存器
//   T7 宽度截断与上边界：ENABLE 写全 1 仅保留低 N_SRC 位；evt[7] 脉冲 -> bit7
// 协议级断言由 axi_lite_checker 提供（回归分析时除 IRQAGG_TB RESULT 外还须 grep "$error"）
//
// 时序说明（与 rv_axi_lite_csr_slv FSM 对齐，沿用 tb_gp0_mailbox 纪律）：
//   * 激励一律 negedge 驱动、DUT 输出 negedge 采样（跨中采样避开 posedge 竞态）
//   * awready(IDLE)/wready(S_WR) 互斥不同拍 => AW/W/B 三段分别等待
//   * bready/rready 在请求前预拉高，并保持过退出沿，其后一个 negedge 再撤销，
//     留 2 拍给 FSM 回 IDLE（提前撤销会把 FSM 卡在 S_WB/S_RR）
//   * 复位用显式负脉冲（异步复位块由 negedge rst_n 触发）
//============================================================================
`timescale 1ns/1ps

module tb_irq_agg;

    localparam CLK_PERIOD = 20;        // 50 MHz
    localparam [31:0] ID_VALUE = 32'h4941_4731;
    localparam [31:0] O_PENDING = 32'h0, O_ENABLE = 32'h4, O_ID = 32'h8, O_RSVD = 32'hC;

    reg clk = 1'b0;
    reg rst_n = 1'b1;
    always #(CLK_PERIOD/2) clk = ~clk;

    integer errors = 0;
    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    //------------------------------------------------------------------------
    // DUT 互连
    //------------------------------------------------------------------------
    reg          awvalid = 1'b0, wvalid = 1'b0, bready = 1'b0;
    reg          arvalid = 1'b0, rready = 1'b0;
    reg  [31:0]  awaddr = 32'd0, wdata = 32'd0, araddr = 32'd0;
    reg  [3:0]   wstrb = 4'hF;
    reg  [7:0]   evt = 8'd0;

    wire         awready, wready, bvalid, arready, rvalid;
    wire [1:0]   bresp, rresp;
    wire [31:0]  rdata;
    wire         irq_out;

    rv_irq_agg #(
        .N_SRC (8)
    ) dut (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (awaddr),
        .awvalid (awvalid),
        .awready (awready),
        .wdata   (wdata),
        .wstrb   (wstrb),
        .wvalid  (wvalid),
        .wready  (wready),
        .bresp   (bresp),
        .bvalid  (bvalid),
        .bready  (bready),
        .araddr  (araddr),
        .arvalid (arvalid),
        .arready (arready),
        .rdata   (rdata),
        .rresp   (rresp),
        .rvalid  (rvalid),
        .rready  (rready),
        .evt     (evt),
        .irq_out (irq_out)
    );

    axi_lite_checker #(.NAME("IRQAGG")) u_chk (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (awaddr),
        .awvalid (awvalid),
        .awready (awready),
        .wdata   (wdata),
        .wstrb   (wstrb),
        .wvalid  (wvalid),
        .wready  (wready),
        .bresp   (bresp),
        .bvalid  (bvalid),
        .bready  (bready),
        .araddr  (araddr),
        .arvalid (arvalid),
        .arready (arready),
        .rdata   (rdata),
        .rresp   (rresp),
        .rvalid  (rvalid),
        .rready  (rready)
    );

    //------------------------------------------------------------------------
    // 检查辅助
    //------------------------------------------------------------------------
    task automatic chk(input [31:0] got, input [31:0] exp);
        begin
            if (got !== exp) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] MISMATCH t=%0t got=%08x exp=%08x", $time, got, exp);
            end
        end
    endtask

    //------------------------------------------------------------------------
    // AXI4-Lite 读写任务（negedge 驱动 / 跨中采样；串行单笔事务）
    //------------------------------------------------------------------------
    task automatic axi_write(input [31:0] a, input [31:0] d, input [3:0] s);
        integer guard;
        begin
            guard = 0;
            @(negedge clk);
            awaddr = a; awvalid = 1'b1;
            wdata  = d; wstrb  = s; wvalid = 1'b0;
            bready = 1'b1;
            // --- AW：IDLE 下 awready 应立即可用；接受沿为下一 posedge ---
            while ((awready !== 1'b1) && (guard < 200)) begin
                @(negedge clk); guard = guard + 1;
            end
            if (awready !== 1'b1) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] TIMEOUT AW addr=%08x", a);
            end
            @(negedge clk);              // AW 已被消费
            awvalid = 1'b0;
            // --- W ---
            wvalid = 1'b1;
            guard = 0;
            while ((wready !== 1'b1) && (guard < 200)) begin
                @(negedge clk); guard = guard + 1;
            end
            if (wready !== 1'b1) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] TIMEOUT W addr=%08x", a);
            end
            @(negedge clk);              // W 已被消费（wr_pulse 产生，进 S_WB）
            wvalid = 1'b0;
            // --- B：bvalid=1 的 negedge 采样 resp；bready 保持过退出沿 ---
            guard = 0;
            while ((bvalid !== 1'b1) && (guard < 200)) begin
                @(negedge clk); guard = guard + 1;
            end
            if (bvalid !== 1'b1) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] TIMEOUT B addr=%08x", a);
            end else if (bresp !== 2'b00) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] BAD_BRESP addr=%08x resp=%b", a, bresp);
            end
            @(negedge clk);              // 退出沿已过（期间 bready=1）-> 回 IDLE
            bready = 1'b0;
            repeat (2) @(negedge clk);   // 留拍给 FSM 稳定
        end
    endtask

    task automatic axi_read(input [31:0] a, output [31:0] val);
        integer guard;
        begin
            guard = 0;
            @(negedge clk);
            araddr = a; arvalid = 1'b1; rready = 1'b1;
            while ((arready !== 1'b1) && (guard < 200)) begin
                @(negedge clk); guard = guard + 1;
            end
            if (arready !== 1'b1) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] TIMEOUT AR addr=%08x", a);
            end
            @(negedge clk);              // AR 已被消费（进 S_RR，rd_idx 锁存）
            arvalid = 1'b0;
            guard = 0;
            while ((rvalid !== 1'b1) && (guard < 200)) begin
                @(negedge clk); guard = guard + 1;
            end
            if (rvalid !== 1'b1) begin
                errors = errors + 1;
                $display("[IRQAGG_TB] TIMEOUT R addr=%08x", a);
                val = 32'hDEAD_DEAD;
            end else begin
                val = rdata;             // 跨中采样：rd_mux 由 rd_idx 组合稳定
                if (rresp !== 2'b00) begin
                    errors = errors + 1;
                    $display("[IRQAGG_TB] BAD_RRESP addr=%08x resp=%b", a, rresp);
                end
            end
            @(negedge clk);              // 退出沿已过（期间 rready=1）-> 回 IDLE
            rready = 1'b0;
            repeat (2) @(negedge clk);
        end
    endtask

    task automatic pulse_evt(input integer idx);
        begin
            @(negedge clk); evt[idx] = 1'b1;
            @(negedge clk); evt[idx] = 1'b0;
        end
    endtask

    //------------------------------------------------------------------------
    // 主测试序列
    //------------------------------------------------------------------------
    reg [31:0] v;
    initial begin
        // 复位（显式负脉冲）
        rst_n = 1'b0;
        repeat (4) @(negedge clk);
        rst_n = 1'b1;
        repeat (2) @(negedge clk);

        //====================================================================
        // T1 复位值与 ID
        //====================================================================
        axi_read(O_PENDING, v); chk(v, 32'd0);
        axi_read(O_ENABLE, v);  chk(v, 32'd0);
        axi_read(O_ID, v);      chk(v, ID_VALUE);
        axi_read(O_RSVD, v);    chk(v, 32'd0);
        chk({31'd0, irq_out}, 32'd0);
        // 无挂起时写 PENDING 应无效（W1C 只清置位位）
        axi_write(O_PENDING, 32'hDEAD_BEEF, 4'hF);
        axi_read(O_PENDING, v); chk(v, 32'd0);

        //====================================================================
        // T2 脉冲置位 + W1C 语义
        //====================================================================
        pulse_evt(0);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0001);
        chk({31'd0, irq_out}, 32'd0);               // enable=0 不拉中断
        axi_write(O_PENDING, 32'h0000_0000, 4'hF);  // 写 0 不清
        axi_read(O_PENDING, v); chk(v, 32'h0000_0001);
        axi_write(O_PENDING, 32'hFFFF_FFFF, 4'hF);  // 写 1 清
        axi_read(O_PENDING, v); chk(v, 32'd0);
        // 字节选通 lane 掩码：bit1 挂起；经 byte1 lane（数据 bit8=1）写不应清 bit1
        pulse_evt(1);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0002);
        axi_write(O_PENDING, 32'h0000_0100, 4'b0010);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0002);
        axi_write(O_PENDING, 32'h0000_0002, 4'b0001);
        axi_read(O_PENDING, v); chk(v, 32'd0);

        //====================================================================
        // T3 使能门控与 irq_out 电平语义
        //====================================================================
        axi_write(O_ENABLE, 32'h0000_0005, 4'hF);   // 使能 bit0/bit2
        pulse_evt(0);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0001);
        chk({31'd0, irq_out}, 32'd1);
        pulse_evt(2);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0005);
        chk({31'd0, irq_out}, 32'd1);
        axi_write(O_PENDING, 32'h0000_0001, 4'hF);  // 清 bit0
        axi_read(O_PENDING, v); chk(v, 32'h0000_0004);
        chk({31'd0, irq_out}, 32'd1);               // bit2 仍使能+挂起
        axi_write(O_PENDING, 32'h0000_0004, 4'hF);  // 清 bit2
        axi_read(O_PENDING, v); chk(v, 32'd0);
        chk({31'd0, irq_out}, 32'd0);
        // 被 enable 屏蔽：pending 置位但 irq 不拉；解除屏蔽立即拉高（电平随组合）
        axi_write(O_ENABLE, 32'h0000_0000, 4'hF);
        pulse_evt(1);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0002);
        chk({31'd0, irq_out}, 32'd0);
        axi_write(O_ENABLE, 32'h0000_0002, 4'hF);
        chk({31'd0, irq_out}, 32'd1);
        axi_write(O_ENABLE, 32'h0000_0000, 4'hF);
        axi_write(O_PENDING, 32'h0000_0002, 4'hF);

        //====================================================================
        // T4 多源同拍
        //====================================================================
        @(negedge clk); evt = 8'h1F;      // bit0..4 五源同时脉冲
        @(negedge clk); evt = 8'h00;
        axi_read(O_PENDING, v); chk(v, 32'h0000_001F);
        axi_write(O_PENDING, 32'hFFFF_FFFF, 4'hF);
        axi_read(O_PENDING, v); chk(v, 32'd0);

        //====================================================================
        // T5 背靠背不丢
        //====================================================================
        // 连续两拍的单脉冲（中间隔一个低拍），粘滞保持
        @(negedge clk); evt[3] = 1'b1;
        @(negedge clk); evt[3] = 1'b0;
        @(negedge clk); evt[3] = 1'b1;
        @(negedge clk); evt[3] = 1'b0;
        axi_read(O_PENDING, v); chk(v, 32'h0000_0008);
        // 交替双源各自锁存
        @(negedge clk); evt = 8'h08;
        @(negedge clk); evt = 8'h10;
        @(negedge clk); evt = 8'h08;
        @(negedge clk); evt = 8'h00;
        axi_read(O_PENDING, v); chk(v, 32'h0000_0018);
        axi_write(O_PENDING, 32'hFFFF_FFFF, 4'hF);
        axi_read(O_PENDING, v); chk(v, 32'd0);

        //====================================================================
        // T6 保留偏移 0xC
        //====================================================================
        axi_write(O_ENABLE, 32'h0000_00A5, 4'hF);
        pulse_evt(4);
        axi_write(O_RSVD, 32'hFFFF_FFFF, 4'hF);      // 写忽略
        axi_read(O_RSVD, v);    chk(v, 32'd0);
        axi_read(O_ENABLE, v);  chk(v, 32'h0000_00A5);
        axi_read(O_PENDING, v); chk(v, 32'h0000_0010);
        axi_write(O_ENABLE, 32'h0000_0000, 4'hF);
        axi_write(O_PENDING, 32'hFFFF_FFFF, 4'hF);

        //====================================================================
        // T7 宽度截断与上边界
        //====================================================================
        axi_write(O_ENABLE, 32'hFFFF_FFFF, 4'hF);    // 仅保留低 N_SRC 位
        axi_read(O_ENABLE, v);  chk(v, 32'h0000_00FF);
        pulse_evt(7);                                 // 上边界源
        axi_read(O_PENDING, v); chk(v, 32'h0000_0080);
        chk({31'd0, irq_out}, 32'd1);                 // enable=0xFF 覆盖 bit7
        axi_write(O_ENABLE, 32'h0000_0000, 4'hF);
        axi_write(O_PENDING, 32'hFFFF_FFFF, 4'hF);
        chk({31'd0, irq_out}, 32'd0);

        //====================================================================
        // 结果
        //====================================================================
        if (errors == 0)
            $display("[IRQAGG_TB] RESULT: PASS (cycles=%0d)", cyc);
        else
            $display("[IRQAGG_TB] RESULT: FAIL errors=%0d (cycles=%0d)", errors, cyc);
        $finish;
    end

    //------------------------------------------------------------------------
    // 全局超时看门狗（~400 us 仿真时间，远大于预期序列长度）
    //------------------------------------------------------------------------
    initial begin
        #(CLK_PERIOD * 20000);
        $display("==== IRQAGG_TB RESULT: TIMEOUT ====");
        $finish;
    end

endmodule
