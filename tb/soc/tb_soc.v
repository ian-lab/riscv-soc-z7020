//============================================================================
// tb_soc.v - SoC 级测试平台（50 MHz，与 MicroZus-20 板载 PL 时钟一致）
//
// 验证内容：
//   * 核经 AXI4-Lite 主桥访问 BRAM 的完整读写通路
//   * 未映射地址返回 DECERR 不挂死
//   * AXI4-Lite 协议断言（见 axi_lite_checker）
//   * 程序自检结果经 0xF000_0000 退出口上报
//============================================================================
`timescale 1ns/1ps

module tb_soc;

    localparam CLK_PERIOD = 20;        // 50 MHz

    reg clk = 1'b0;
    reg rst_n = 1'b0;

    always #(CLK_PERIOD/2) clk = ~clk;

    wire [3:0]  led;
    wire        uart_tx;
    wire        sim_exit;
    wire [31:0] sim_code, sim_fail_id;

    reg [3:0] key    = 4'b1010;      // 按键：K2/K4 按下（低有效），程序期望读到 0xA
    reg       uart_rx = 1'b1;

    // ---------------- DUT ----------------
    // DDR_EN=0：0x4000_0000 窗口无物理通路（纯 BRAM 仿真，回归旧行为）
    riscv_soc #(
        .RESET_PC    (32'h0000_0000),
        .SIM_EXIT_EN (1'b1),
        .DDR_EN      (1'b0)
    ) dut (
        .clk         (clk),
        .rst_n       (rst_n),
        .led         (led),
        .key         (key),
        .uart_tx     (uart_tx),
        .uart_rx     (uart_rx),
        .sim_exit    (sim_exit),
        .sim_code    (sim_code),
        .sim_fail_id (sim_fail_id),
        // DDR 主口悬空（DDR_EN=0，窗口无物理通路）
        .m_ddr_awaddr  (),
        .m_ddr_awvalid (),
        .m_ddr_awready (1'b0),
        .m_ddr_wdata   (),
        .m_ddr_wstrb   (),
        .m_ddr_wvalid  (),
        .m_ddr_wready  (1'b0),
        .m_ddr_bresp   (2'b00),
        .m_ddr_bvalid  (1'b0),
        .m_ddr_bready  (),
        .m_ddr_araddr  (),
        .m_ddr_arvalid (),
        .m_ddr_arready (1'b0),
        .m_ddr_rdata   (32'd0),
        .m_ddr_rresp   (2'b00),
        .m_ddr_rvalid  (1'b0),
        .m_ddr_rready  (),
        // GP0 mailbox 悬空（无 PS GP0 源）：输入绑死防 X 传播
        .gp0_awaddr  (32'd0),
        .gp0_awvalid (1'b0),
        .gp0_awready (),
        .gp0_wdata   (32'd0),
        .gp0_wstrb   (4'd0),
        .gp0_wvalid  (1'b0),
        .gp0_wready  (),
        .gp0_bresp   (),
        .gp0_bvalid  (),
        .gp0_bready  (1'b0),
        .gp0_araddr  (32'd0),
        .gp0_arvalid (1'b0),
        .gp0_arready (),
        .gp0_rdata   (),
        .gp0_rresp   (),
        .gp0_rvalid  (),
        .gp0_rready  (1'b0)
    );

    // ---------------- AXI4-Lite 协议检查 ----------------
    axi_lite_checker #(
        .NAME ("mst")
    ) u_chk (
        .clk     (clk),
        .rst_n   (rst_n),
        .awaddr  (dut.m_awaddr),
        .awvalid (dut.m_awvalid),
        .awready (dut.m_awready),
        .wdata   (dut.m_wdata),
        .wstrb   (dut.m_wstrb),
        .wvalid  (dut.m_wvalid),
        .wready  (dut.m_wready),
        .bresp   (dut.m_bresp),
        .bvalid  (dut.m_bvalid),
        .bready  (dut.m_bready),
        .araddr  (dut.m_araddr),
        .arvalid (dut.m_arvalid),
        .arready (dut.m_arready),
        .rdata   (dut.m_rdata),
        .rresp   (dut.m_rresp),
        .rvalid  (dut.m_rvalid),
        .rready  (dut.m_rready)
    );

    // ---------------- 调试开关 ----------------
    reg dbg;
    initial dbg = $test$plusargs("dbg");

    // ---------------- UART 行为模型（115200 8N1，DIV=434 @ 50 MHz） ----------------
    localparam integer BIT_NS = 8680;      // 434 × 20 ns

    reg  [7:0] txbuf [0:1023];
    integer    txcnt = 0;
    integer    k1, k2, k3;
    reg  [7:0] k_char = 8'h4B;              // 待发送字符 'K'

    // 发送端：仿真开始 100 us 后发一个 'K'
    initial begin
        #100000;
        uart_rx = 1'b0;                     // 起始位
        #(BIT_NS);
        for (k1 = 0; k1 < 8; k1 = k1 + 1) begin
            uart_rx = k_char[k1];
            #(BIT_NS);
        end
        uart_rx = 1'b1;                     // 停止位
        #(BIT_NS);
    end

    // 接收端：解出 DUT 发出的每个字节
    reg [7:0] rxsh;
    always begin
        @(negedge uart_tx);
        #(BIT_NS + BIT_NS / 2);             // 半位后进入 bit0 中点
        for (k2 = 0; k2 < 8; k2 = k2 + 1) begin
            rxsh[k2] = uart_tx;
            #(BIT_NS);
        end
        if (txcnt < 1024) txbuf[txcnt] = rxsh;
        txcnt = txcnt + 1;
    end

    integer wr_log = 0;
    integer cyc = 0;

    always @(posedge clk) begin
        cyc = cyc + 1;
        if (dbg) begin
            if (dut.m_awvalid && dut.m_awready) begin
                if (wr_log < 24)
                    $display("  [cyc %0d] AXI WR %08x <= %08x", cyc, dut.m_awaddr, dut.m_wdata);
                wr_log = wr_log + 1;
            end
            if (dut.u_uart.wr_pulse)
                $display("  [cyc %0d] UART WR idx=%0d data=%02x busy=%b div=%0d",
                         cyc, dut.u_uart.wr_idx, dut.u_uart.wr_data[7:0],
                         dut.u_uart.tx_busy, dut.u_uart.div_q);
        end
    end

    // 退出点探针：记录最近 16 条提交的 PC，便于定位异常路径
    reg [31:0] hist [0:15];
    integer    hidx = 0;
    integer    hi;

    always @(posedge clk) begin
        if (dut.u_core.commit_valid) begin
            hist[hidx % 16] <= dut.u_core.commit_pc;
            hidx <= hidx + 1;
        end
    end

    always @(posedge clk) begin
        if (dbg && sim_exit) begin
            $display("  [exit] pc=%08x mcause=%08x mepc=%08x sp=%08x ra=%08x",
                     dut.u_core.wb_pc, dut.u_core.u_csr.mcause, dut.u_core.u_csr.mepc,
                     dut.u_core.u_rf.rf[2], dut.u_core.u_rf.rf[1]);
            $display("  最近 16 条 PC: ");
            for (hi = 0; hi < 16; hi = hi + 1)
                $write("%08x ", hist[(hidx + hi) % 16]);
            $write("\n");
        end
    end

    // 启动循环监视
    integer loop_n = 0;
    always @(posedge clk) begin
        if (dbg && dut.u_core.commit_valid &&
            dut.u_core.commit_pc >= 32'h10 && dut.u_core.commit_pc <= 32'h2c &&
            loop_n < 20) begin
            $display("  [loop] pc=%08x instr=%08x rd=%0d val=%08x",
                     dut.u_core.commit_pc, dut.u_core.commit_instr,
                     dut.u_core.commit_rd, dut.u_core.commit_rd_data);
            loop_n = loop_n + 1;
        end
    end

    // JAL 提交监视：确认 ra 是否按 pc+4 写回
    always @(posedge clk) begin
        if (dbg && dut.u_core.commit_valid && (dut.u_core.commit_instr[6:0] == 7'h6f))
            $display("  [jal] pc=%08x rd=%0d val=%08x",
                     dut.u_core.commit_pc, dut.u_core.commit_rd, dut.u_core.commit_rd_data);
    end

    // ---------------- 程序装载 ----------------
    reg [1023:0] prog_file;

    initial begin
        if (!$value$plusargs("prog=%s", prog_file)) begin
            prog_file = "../out/test_basic.hex";
        end
        $display("program: %0s（由 BRAM 的 $readmemh(\"prog.hex\") 预载）", prog_file);
        #100 rst_n = 1'b1;

        // 预载自检：第 0 条指令不应为 0，否则说明 prog.hex 没被找到
        if (dut.u_bram.mem[0] === 32'h0 || ^dut.u_bram.mem[0] === 1'bx)
            $display("  警告：BRAM 未正确预载（mem[0]=%08x），检查工作目录下 prog.hex",
                     dut.u_bram.mem[0]);
    end

    // ---------------- 结果上报 ----------------
    integer cycles = 0;
    always @(posedge clk) begin
        if (rst_n) cycles <= cycles + 1;
    end

    // ---------------- 性能剖析：统计剖析窗口内的退休指令数 ----------------
    // 窗口由程序的 start_time()/stop_time() 通过写 0xF000_0008 打开/关闭，
    // 因此正好覆盖 CoreMark 的计时区间，用来算 IPC。
    integer prof_instr = 0;
    integer prof_ld    = 0;      // 窗口内的数据读事务
    integer prof_st    = 0;      // 窗口内的数据写事务

    always @(posedge clk) begin
        if (rst_n && dut.u_misc_slv.prof_en) begin
            if (dut.u_core.commit_valid)
                prof_instr <= prof_instr + 1;
            // 用 AXI 握手统计事务：本 SoC 取指走 BRAM 直连，AXI 上只有数据访问
            if (dut.m_arvalid && dut.m_arready)
                prof_ld <= prof_ld + 1;
            if (dut.m_awvalid && dut.m_awready)
                prof_st <= prof_st + 1;
        end
    end

    always @(posedge clk) begin
        if (sim_exit) begin
            if (sim_code[0]) begin
                // 交叉核对：test_basic 在 scratch+64 处累加 0..9 应得 45
                if ($test$plusargs("chk_bram") && dut.u_bram.mem[260] !== 32'd45)
                    $display("  警告：BRAM 校验值不符，实际 %0d（期望 45）",
                             dut.u_bram.mem[260]);

                // 串口输出核对
                $write("  ---- UART 输出（%0d 字节）----\n", txcnt);
                for (k3 = 0; k3 < txcnt && k3 < 1024; k3 = k3 + 1) begin
                    if (txbuf[k3] == 8'h0A)
                        $write("\n");
                    else if (txbuf[k3] == 8'h0D)
                        ;                                  // 丢弃 CR
                    else if (txbuf[k3] >= 8'h20 && txbuf[k3] < 8'h7F)
                        $write("%c", txbuf[k3]);
                    else
                        $write(".");
                end
                $write("\n  ---- UART 结束 ----\n");
                if ($test$plusargs("chk_hi") &&
                    (txcnt < 2 || txbuf[0] !== 8'h48 || txbuf[1] !== 8'h49))
                    $display("  警告：UART 前两字节不是 \"HI\"（实际 %02x %02x）",
                             txbuf[0], txbuf[1]);
                $display("==== SOC RESULT: PASS  (cycles=%0d) ====", cycles);
                if (prof_instr > 0)
                    $display("  PROFILE: 指令 %0d / 读 %0d / 写 %0d  (cycles=%0d)",
                             prof_instr, prof_ld, prof_st, cycles);
            end else begin
                $display("==== SOC RESULT: FAIL (case %0d, cycles=%0d) ====",
                         sim_fail_id, cycles);
            end
            $finish;
        end
    end

    // ---------------- 超时（可用 +timeout_ns=... 覆盖，默认 40 ms = 2M 周期） ----------------
    integer timeout_ns;
    initial begin
        if (!$value$plusargs("timeout_ns=%d", timeout_ns))
            timeout_ns = 40000000;
        #(timeout_ns);
        $display("==== SOC RESULT: TIMEOUT ====");
        $display("  mtime=%0d mtimecmp=%0d", dut.u_clint.mtime, dut.u_clint.mtimecmp);
        $display("  mstatus=%08x mie=%08x mtvec=%08x mepc=%08x",
                 dut.u_core.u_csr.mstatus, dut.u_core.u_csr.mie_r,
                 dut.u_core.u_csr.mtvec, dut.u_core.u_csr.mepc);
        $display("  clint_irq=%b uart_irq=%b", dut.clint_irq, dut.uart_irq);
        $display("  uart: div=%0d busy=%b line=%b cnt=%0d bit=%0d rx_valid=%b",
                 dut.u_uart.div_q, dut.u_uart.tx_busy, dut.u_uart.tx_line,
                 dut.u_uart.tx_cnt, dut.u_uart.tx_bit, dut.u_uart.rx_valid);
        $finish;
    end

endmodule
