//============================================================================
// tb_core.v - 单核定向测试平台
//
// 存储器模型：
//   imem : 64 KB，同步读，固定 1 拍延迟（对应 BRAM 输出寄存）
//   dmem : 64 KB，req -> 下一拍 ack
//   0xF000_0000 : 测试结果魔数口（写 1 = 通过，写 0 = 失败）
//   0xF000_0004 : 失败测试编号
//============================================================================
`timescale 1ns/1ps

module tb_core;

    localparam MEM_WORDS = 16384;      // 64 KB

    reg clk = 1'b0;
    reg rst_n = 1'b0;

    always #5 clk = ~clk;

    // ---------------- 指令存储 ----------------
    reg  [31:0] imem [0:MEM_WORDS-1];
    reg  [31:0] imem_rdata;
    wire [31:0] imem_addr;

    always @(posedge clk) begin
        imem_rdata <= imem[imem_addr[15:2]];
    end

    // ---------------- 数据存储 ----------------
    reg  [31:0] dmem [0:MEM_WORDS-1];
    reg  [31:0] dmem_rdata;
    reg         dmem_ack;
    wire [31:0] dmem_addr;
    wire        dmem_req, dmem_we;
    wire [3:0]  dmem_be;
    wire [31:0] dmem_wdata;

    integer i;
    reg [31:0] fail_id;
    reg        done;

    // ---------------- DUT ----------------
    wire        commit_valid;
    wire [31:0] commit_pc, commit_instr, commit_rd_data;
    wire        commit_rd_we;
    wire [4:0]  commit_rd;

    riscv_core #(
        .RESET_PC (32'h0000_0000)
    ) dut (
        .clk          (clk),
        .rst_n        (rst_n),
        .imem_addr    (imem_addr),
        .imem_rdata   (imem_rdata),
        .dmem_addr    (dmem_addr),
        .dmem_req     (dmem_req),
        .dmem_we      (dmem_we),
        .dmem_be      (dmem_be),
        .dmem_wdata   (dmem_wdata),
        .dmem_ack     (dmem_ack),
        .dmem_rdata   (dmem_rdata),
        .irq_timer    (1'b0),
        .irq_ext      (1'b0),
        .commit_valid (commit_valid),
        .commit_pc    (commit_pc),
        .commit_instr (commit_instr),
        .commit_rd_we (commit_rd_we),
        .commit_rd    (commit_rd),
        .commit_rd_data (commit_rd_data)
    );

    // ---------------- 数据访问模型 ----------------
    integer b;
    always @(posedge clk) begin
        dmem_ack <= 1'b0;
        if (dmem_req) begin
            dmem_ack <= 1'b1;
            if (dmem_we) begin
                if (dmem_addr == 32'hF000_0000) begin
                    if (dmem_wdata[0]) begin
                        $display("[%0t] TEST PASS", $time);
                        report_pass();
                    end else begin
                        $display("[%0t] TEST FAIL at case %0d", $time, fail_id);
                        report_fail();
                    end
                end else if (dmem_addr == 32'hF000_0004) begin
                    fail_id <= dmem_wdata;
                end else if (dmem_addr[31:16] == 16'h0000) begin
                    for (b = 0; b < 4; b = b + 1)
                        if (dmem_be[b])
                            dmem[dmem_addr[15:2]][b*8 +: 8] <= dmem_wdata[b*8 +: 8];
                end else begin
                    $display("[%0t] ERROR: bad write addr %08x", $time, dmem_addr);
                end
            end else begin
                if (dmem_addr[31:16] == 16'h0000)
                    dmem_rdata <= dmem[dmem_addr[15:2]];
                else
                    dmem_rdata <= 32'h0;
            end
        end
    end

    // ---------------- 工具 ----------------
    task report_pass;
        begin
            done = 1'b1;
            $display("==== RESULT: PASS ====");
            $finish;
        end
    endtask

    task report_fail;
        begin
            done = 1'b1;
            $display("==== RESULT: FAIL (case %0d) ====", fail_id);
            $finish;
        end
    endtask

    // ---------------- 初始化 ----------------
    reg [1023:0] prog_file;
    reg          trace_on;

    initial begin
        for (i = 0; i < MEM_WORDS; i = i + 1) begin
            imem[i] = 32'h00000013;   // nop
            dmem[i] = 32'h0;
        end
        fail_id  = 32'hFFFF_FFFF;
        done     = 1'b0;

        if (!$value$plusargs("prog=%s", prog_file)) begin
            prog_file = "out/test_basic.hex";
        end
        trace_on = $test$plusargs("trace");

        $display("loading program: %0s", prog_file);
        $readmemh(prog_file, imem);

        #20 rst_n = 1'b1;
    end

    // ---------------- 提交轨迹 ----------------
    reg dbg_on;
    initial dbg_on = $test$plusargs("dbg");

    always @(posedge clk) begin
        if (commit_valid) begin
            if (imem[commit_pc[15:2]] !== commit_instr)
                $display("[%0t] MISMATCH pc=%08x commit_instr=%08x mem_instr=%08x",
                         $time, commit_pc, commit_instr, imem[commit_pc[15:2]]);
        end
        if (dbg_on) begin
            if (dut.ex_csr_we)
                $display("  [%0t] CSRW addr=%03x data=%08x",
                         $time, dut.dx_instr[31:20], dut.ex_csr_wdata);
            if (dut.flush)
                $display("  [%0t] FLUSH dx_pc=%08x dx_instr=%08x redirect=%08x taken=%b trap=%b mret=%b",
                         $time, dut.dx_pc, dut.dx_instr, dut.redirect_pc,
                         dut.ex_taken, dut.trap_take, dut.ex_mret);
            if (dmem_req)
                $display("  [%0t] MEM %s addr=%08x data=%08x be=%b",
                         $time, dmem_we ? "WR" : "RD", dmem_addr, dmem_wdata, dmem_be);
            if (commit_valid)
                $display("  [%0t] pc=%08x instr=%08x rd=%0d val=%08x",
                         $time, commit_pc, commit_instr,
                         commit_rd_we ? commit_rd : 0, commit_rd_data);
        end else if (trace_on && commit_valid) begin
            if (commit_rd_we)
                $display("  [%0t] pc=%08x instr=%08x  x%0d <= %08x",
                         $time, commit_pc, commit_instr, commit_rd, commit_rd_data);
            else
                $display("  [%0t] pc=%08x instr=%08x", $time, commit_pc, commit_instr);
        end
    end

    // ---------------- 超时 ----------------
    initial begin
        #500000;
        if (!done) begin
            $display("==== RESULT: TIMEOUT ====");
            $finish;
        end
    end

endmodule
