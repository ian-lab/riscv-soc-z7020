//============================================================================
// tb_cnn.v - P6 CNN 加速器单元测试（纯仿真，不依赖 Vivado/PS7）
//
// DUT：rv_cnn（自包含引擎，寄存器接口直驱，镜像 riscv_soc.v 的 d_* 截取语义：
//       reg_req 单拍脉冲、读组合回、写单拍采样）
//
// 黄金数据（tb/accel/golden/，由 scripts/gen_cnn_tb_hex.py 生成）：
//   weights_blob.hex  权重 blob（布局同 docs/P6_CNN_PLAN.md §3.3）
//   test_px.hex       10 张 MNIST 测试图原始像素（TB 负责 >>1 预移位，同固件纪律）
//   golden_logits.hex P8b 板级实测 SW logits —— HW 复刻同一算法/顺序/舍入，
//                     本 TB 按【逐位一致】硬判据比对
//
// 测试项：
//   T1 复位默认值与寄存器回读
//   T2 错误路径 err1/err2/err3/err4 + 计数不变性
//   T3 图 0 端到端逐位一致 + CYCLES 区间 + done 粘滞/GO 清除 + CLR_IN 重灌
//   T4 图 1..9 逐位一致 + 十跑 CYCLES 完全相等（确定性断言）
//   T5 运行中途复位恢复
//   T6 调试窥探（wmem/amem/logits 区抽查；遵守写指针后隔 >=1 拍再读纪律）
//
// 回归纪律：除 RESULT 行外，必须 grep 运行日志中的 ERROR/FATAL。
//============================================================================
`timescale 1ns/1ps

module tb_cnn;

    localparam CLK_PERIOD = 20;        // 50 MHz

    reg clk = 1'b0;
    reg rst_n = 1'b0;
    always #(CLK_PERIOD/2) clk = ~clk;

    integer errors = 0;
    integer cyc = 0;
    always @(posedge clk) cyc = cyc + 1;

    //------------------------------------------------------------------------
    // DUT 接口
    //------------------------------------------------------------------------
    reg         reg_req = 1'b0;
    reg         reg_we = 1'b0;
    reg [7:0]   reg_off = 8'd0;
    reg [31:0]  reg_wdata = 32'd0;
    reg [3:0]   reg_be = 4'hF;
    wire [31:0] reg_rdata;

    rv_cnn dut (
        .clk        (clk),
        .rst_n      (rst_n),
        .reg_req    (reg_req),
        .reg_we     (reg_we),
        .reg_off    (reg_off),
        .reg_wdata  (reg_wdata),
        .reg_be     (reg_be),
        .reg_rdata  (reg_rdata)
    );

    //------------------------------------------------------------------------
    // 黄金数据
    //------------------------------------------------------------------------
    reg [7:0]  blob [0:9199];
    reg [7:0]  pxg  [0:7839];
    reg [31:0] gold [0:99];

    initial begin
        $readmemh("golden/weights_blob.hex", blob);
        $readmemh("golden/test_px.hex", pxg);
        $readmemh("golden/golden_logits.hex", gold);
    end

    //------------------------------------------------------------------------
    // 总线任务（negedge 驱动，镜像单拍脉冲语义）
    //------------------------------------------------------------------------
    task cnn_wr(input [7:0] off, input [31:0] dat);
        begin
            @(negedge clk);
            reg_req = 1'b1; reg_we = 1'b1; reg_off = off;
            reg_wdata = dat; reg_be = 4'hF;
            @(negedge clk);
            reg_req = 1'b0; reg_we = 1'b0;
        end
    endtask

    task cnn_wr_be(input [7:0] off, input [31:0] dat, input [3:0] be);
        begin
            @(negedge clk);
            reg_req = 1'b1; reg_we = 1'b1; reg_off = off;
            reg_wdata = dat; reg_be = be;
            @(negedge clk);
            reg_req = 1'b0; reg_we = 1'b0;
        end
    endtask

    reg [31:0] g_rd;
    task cnn_rd(input [7:0] off);
        begin
            @(negedge clk);
            reg_req = 1'b1; reg_we = 1'b0; reg_off = off; reg_be = 4'hF;
            #1;
            g_rd = reg_rdata;
            @(negedge clk);
            reg_req = 1'b0;
        end
    endtask

    task chk32(input [31:0] got, input [31:0] exp, input [8*32-1:0] tag);
        begin
            if (got !== exp) begin
                errors = errors + 1;
                $display("[CNN_TB] ERROR %0s: got %h exp %h", tag, got, exp);
            end
        end
    endtask

    //------------------------------------------------------------------------
    // 业务任务
    //------------------------------------------------------------------------
    task load_weights;
        integer i;
        reg [31:0] w;
        begin
            for (i = 0; i < 2300; i = i + 1) begin
                w = {blob[4*i+3], blob[4*i+2], blob[4*i+1], blob[4*i+0]};
                cnn_wr(8'h98, w);
            end
        end
    endtask

    task load_image(input integer n);
        integer i;
        reg [31:0] w;
        begin
            cnn_wr(8'h80, 32'h2);              // CLR_IN
            for (i = 0; i < 196; i = i + 1) begin
                w = {(pxg[n*784+4*i+3] >> 1), (pxg[n*784+4*i+2] >> 1),
                     (pxg[n*784+4*i+1] >> 1), (pxg[n*784+4*i+0] >> 1)};
                cnn_wr(8'h90, w);
            end
        end
    endtask

    integer run_cycles;
    task go_wait;
        integer polls;
        reg [31:0] st;
        begin
            run_cycles = -1;
            cnn_wr(8'h80, 32'h1);              // GO
            polls = 0;
            while (run_cycles < 0 && polls < 120000) begin
                repeat (4) @(posedge clk);
                cnn_rd(8'h84);
                st = g_rd;
                if (st === 32'bx) begin
                    errors = errors + 1;
                    $display("[CNN_TB] ERROR: STATUS went X during run");
                    run_cycles = -2;
                end else if (st[1]) begin
                    cnn_rd(8'h88);
                    run_cycles = g_rd;
                end
                polls = polls + 1;
            end
            if (run_cycles == -1) begin
                errors = errors + 1;
                $display("[CNN_TB] ERROR: run timeout after %0d polls", polls);
            end
        end
    endtask

    task check_logits(input integer n);
        integer k;
        reg [31:0] v;
        integer bad;
        begin
            bad = 0;
            for (k = 0; k < 10; k = k + 1) begin
                cnn_rd(8'hA4 + 4*k);
                v = g_rd;
                if (v !== gold[n*10+k]) begin
                    bad = bad + 1;
                    errors = errors + 1;
                    $display("[CNN_TB] ERROR: img%0d logit[%0d] got %h exp %h",
                             n, k, v, gold[n*10+k]);
                end
            end
            if (bad == 0)
                $display("[CNN_TB] img%0d logits BIT-EXACT (10/10)", n);
        end
    endtask

    integer cyc_img0;

    //------------------------------------------------------------------------
    // 轮询等待 done（不发 GO）
    //------------------------------------------------------------------------
    task poll_done;
        integer polls;
        reg [31:0] st;
        begin
            st = 32'd0;
            polls = 0;
            while (!st[1] && polls < 120000) begin
                repeat (4) @(posedge clk);
                cnn_rd(8'h84);
                st = g_rd;
                polls = polls + 1;
            end
            if (!st[1]) begin
                errors = errors + 1;
                $display("[CNN_TB] ERROR: poll_done timeout");
            end
        end
    endtask

    //------------------------------------------------------------------------
    // T1 复位默认值与寄存器回读
    //------------------------------------------------------------------------
    task t1_reset_regs;
        begin
            cnn_rd(8'h80); chk32(g_rd, 32'd0, "CTRL_R");
            cnn_rd(8'h84); chk32(g_rd, 32'd0, "STATUS");
            cnn_rd(8'h88); chk32(g_rd, 32'd0, "CYCLES");
            cnn_rd(8'h8C); chk32(g_rd, 32'd0, "IN_CNT");
            cnn_rd(8'h94); chk32(g_rd, 32'd0, "WT_CNT");
            cnn_rd(8'h9C); chk32(g_rd, 32'd0, "DBG_PTR");
            cnn_rd(8'hA4); chk32(g_rd, 32'd0, "LOGIT0");
            cnn_rd(8'hC8); chk32(g_rd, 32'd0, "LOGIT9");
            $display("[CNN_TB] T1 reset regs done");
        end
    endtask

    //------------------------------------------------------------------------
    // T2 错误路径：err1/err4/err2/err3 + 计数不变性 + 粘滞语义
    //------------------------------------------------------------------------
    task t2_errors;
        begin
            // err1：空状态 GO（输入优先于权重）
            cnn_wr(8'h80, 32'h1);
            cnn_rd(8'h84);
            chk32(g_rd, 32'h14, "T2_err1");
            // err4：IN_DATA 非全字写，计数不变
            cnn_wr_be(8'h90, 32'hDEAD_BEEF, 4'b0011);
            cnn_rd(8'h84);
            chk32(g_rd, 32'h44, "T2_err4a");
            cnn_rd(8'h8C);
            chk32(g_rd, 32'd0, "T2_in_cnt_hold");
            // err4：WT_DATA 非全字写
            cnn_wr_be(8'h98, 32'hCAFE_F00D, 4'b1100);
            cnn_rd(8'h84);
            chk32(g_rd, 32'h44, "T2_err4b");
            cnn_rd(8'h94);
            chk32(g_rd, 32'd0, "T2_wt_cnt_hold");
            // err2：输入灌满、权重为空时 GO
            load_image(0);
            cnn_rd(8'h8C);
            chk32(g_rd, 32'd784, "T2_in_full");
            cnn_wr(8'h80, 32'h1);
            cnn_rd(8'h84);
            chk32(g_rd, 32'h24, "T2_err2");
            // err3：双满 GO 被接受 -> busy 中再 GO
            load_weights;
            cnn_rd(8'h94);
            chk32(g_rd, 32'd9200, "T2_wt_full");
            cnn_wr(8'h80, 32'h1);
            repeat (20) @(posedge clk);
            cnn_wr(8'h80, 32'h1);
            cnn_rd(8'h84);
            chk32(g_rd, 32'h35, "T2_err3");
            // 跑完：done 粘滞置位，err/code 保持到下次成功 GO
            poll_done;
            cnn_rd(8'h84);
            chk32(g_rd, 32'h36, "T2_sticky");
            $display("[CNN_TB] T2 errors done");
        end
    endtask

    //------------------------------------------------------------------------
    // T3 图 0 端到端：逐位一致 + CYCLES 区间 + done/GO 清除 + CLR_IN 重灌
    //------------------------------------------------------------------------
    task t3_img0;
        begin
            load_weights;
            load_image(0);
            go_wait;
            if (run_cycles >= 0) begin
                cyc_img0 = run_cycles;
                $display("[CNN_TB] T3 img0 cycles=%0d", run_cycles);
                if (run_cycles < 250000 || run_cycles > 450000) begin
                    errors = errors + 1;
                    $display("[CNN_TB] ERROR: T3 cycles %0d out of band [250K,450K]",
                             run_cycles);
                end
            end
            check_logits(0);
            cnn_rd(8'h84);
            chk32(g_rd & 32'hF, 32'h2, "T3_done");
            // CLR_IN 重灌 + 二次 GO：done 被清除、busy 置位、结果复现
            load_image(0);
            cnn_wr(8'h80, 32'h1);
            cnn_rd(8'h84);
            chk32(g_rd & 32'hF, 32'h1, "T3_go2_busy");
            poll_done;
            check_logits(0);
            $display("[CNN_TB] T3 done");
        end
    endtask

    //------------------------------------------------------------------------
    // T4 图 1..9：逐位一致 + 与图 0 周期数完全相等（确定性断言）
    //------------------------------------------------------------------------
    task t4_images;
        integer n;
        begin
            for (n = 1; n < 10; n = n + 1) begin
                load_image(n);
                go_wait;
                if (run_cycles >= 0) begin
                    $display("[CNN_TB] T4 img%0d cycles=%0d", n, run_cycles);
                    if (run_cycles != cyc_img0) begin
                        errors = errors + 1;
                        $display("[CNN_TB] ERROR: img%0d cycles %0d != img0 %0d",
                                 n, run_cycles, cyc_img0);
                    end
                end
                check_logits(n);
            end
            $display("[CNN_TB] T4 done");
        end
    endtask

    //------------------------------------------------------------------------
    // T5 运行中途复位恢复
    //------------------------------------------------------------------------
    task t5_reset_midway;
        begin
            load_weights;
            load_image(0);
            cnn_wr(8'h80, 32'h1);
            repeat (50000) @(posedge clk);
            rst_n = 1'b0;
            repeat (4) @(posedge clk);
            rst_n = 1'b1;
            repeat (4) @(posedge clk);
            cnn_rd(8'h84); chk32(g_rd, 32'd0, "T5_STATUS");
            cnn_rd(8'h8C); chk32(g_rd, 32'd0, "T5_IN_CNT");
            cnn_rd(8'h94); chk32(g_rd, 32'd0, "T5_WT_CNT");
            // 干净全跑复现
            load_weights;
            load_image(0);
            go_wait;
            check_logits(0);
            if (run_cycles >= 0 && run_cycles != cyc_img0) begin
                errors = errors + 1;
                $display("[CNN_TB] ERROR: T5 recovery cycles %0d != %0d",
                         run_cycles, cyc_img0);
            end
            $display("[CNN_TB] T5 recovery done, cycles=%0d", run_cycles);
        end
    endtask

    //------------------------------------------------------------------------
    // T6 调试窥探（前置：权重已灌、图 0 已跑完；遵守写指针后隔拍纪律）
    //------------------------------------------------------------------------
    task t6_peek;
        reg [31:0] expw;
        begin
            // wmem 字 0 == blob 首字（LSB-first 打包）
            expw = {blob[3], blob[2], blob[1], blob[0]};
            cnn_wr(8'h9C, {1'b1, 13'd0});
            cnn_rd(8'h84);
            cnn_rd(8'hA0);
            chk32(g_rd, expw, "T6_wmem0");
            // amem IN_BUF 字 0 == 图 0 首字打包像素（>>1 预移位）
            expw = {(pxg[3] >> 1), (pxg[2] >> 1), (pxg[1] >> 1), (pxg[0] >> 1)};
            cnn_wr(8'h9C, {1'b0, 13'd0});
            cnn_rd(8'h84);
            cnn_rd(8'hA0);
            chk32(g_rd, expw, "T6_inbuf0");
            // logits 区字 (AB_LG>>2)=3648 == gold[0]
            cnn_wr(8'h9C, {1'b0, 13'd3648});
            cnn_rd(8'h84);
            cnn_rd(8'hA0);
            chk32(g_rd, gold[0], "T6_lg0");
            // busy 期间 DBG_RDATA 门控返 0
            cnn_wr(8'h80, 32'h1);
            cnn_rd(8'hA0);
            chk32(g_rd, 32'd0, "T6_dbg_busy");
            poll_done;
            $display("[CNN_TB] T6 peek done");
        end
    endtask

    //------------------------------------------------------------------------
    // 主流程
    //------------------------------------------------------------------------
    initial begin
        rst_n = 1'b0;
        repeat (8) @(posedge clk);
        rst_n = 1'b1;
        repeat (4) @(posedge clk);

        t1_reset_regs;
        t2_errors;

        rst_n = 1'b0; repeat (4) @(posedge clk); rst_n = 1'b1;
        repeat (4) @(posedge clk);
        t3_img0;
        t4_images;

        rst_n = 1'b0; repeat (4) @(posedge clk); rst_n = 1'b1;
        repeat (4) @(posedge clk);
        t5_reset_midway;
        t6_peek;

        if (errors == 0)
            $display("[CNN_TB] RESULT: PASS (cycles=%0d)", cyc);
        else
            $display("[CNN_TB] RESULT: FAIL errors=%0d (cycles=%0d)", errors, cyc);
        $finish;
    end

    // 全局看门狗（预期总时长 ~15 跑 x ~332K cycles + 灌入/轮询开销，留 ~2x 余量）
    initial begin
        #500_000_000;
        $display("[CNN_TB] ERROR: global watchdog timeout");
        $finish;
    end

endmodule
