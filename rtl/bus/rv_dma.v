//============================================================================
// rv_dma.v - P5 块搬移引擎：DDR↔BRAM / DDR→DDR，CPU 编程、轮询完成
//
// 形态（docs/P5_DMA_PLAN.md §3.2）：
//   * 寄存器窗口 0xF000_0060..0x007C（misc 页空闲区）。SoC 在 d_* 层做窗口
//     命中拦截（仿 cache-maint 先例），本模块只观察被 qualify 后的总线信号，
//     无独立握手：读为组合 mux，写为单拍采样。固件纪律：先写 SRC/DST/LEN，
//     再写 CTRL(GO)，分两拍以上；busy 期间配置写入忽略。
//   * DDR 侧经 rv_ddr_arb owner D 共享单拍 HP0 通路：读通道保持 RD_CAP 笔
//     outstanding 流水线；写通道单事务微 FSM（AW/W 成对），WR_CAP 限 B 在途。
//   * DDR 地址约定与 rv_ddr_slv 同款：寄存器保存 SoC 视图（0x4xxx_xxxx），
//     主口输出减 0x3000_0000 转 HP0/PS 视图（0x1xxx_xxxx）后再上共享口。
//   * BRAM 侧经 rv_bram_port_mux 用户口：req 电平保持到 b_launch（组合脉冲，
//     访问当拍提交），推进只在 launch 拍；读数据下一拍 b_rvalid/b_rdata。
//   * 一致性不新造硬件：复用 P3-1 flush/invalidate（0xF000_0054/58）。
//     顺序规则：DMA 读 DDR 源前若 CPU 写过 -> 先 flush；DMA 写 DDR 目的后
//     若 CPU 要读 -> 先 invalidate。魔数页 0x4000_0xxx 以 err_code=3 避让。
//
// 寄存器（reg_off = d_addr[7:0]，基址 0x60；wi = reg_off[7:2]）：
//   wi=0 CTRL    W: [1:0]=DIR(00 DDR->BRAM, 01 BRAM->DDR, 10 DDR->DDR)
//                    [2]=GO（写 1 启动）
//                R: {29'd0, DIR, 1'b0}
//   wi=1 SRC     W/R 源地址（SoC 视图，字对齐）
//   wi=2 DST     W/R 目的地址（字对齐）
//   wi=3 LEN     W/R 字节数，必须 4 的倍数且非零
//   wi=4 STATUS  R: [0]busy [1]done(粘滞,下次GO清) [2]err [7:4]err_code
//   wi=5 CYCLES  R: 引擎活动周期数（RUN 期间递增，完成后冻结）
//   wi=6 BYTES_DONE R: 已完成字节数（进度）
//   wi=7 保留    R: 0
//   err_code: 1=参数未对齐/零长 2=区域/跨度越界 3=魔数页重叠 4=busy中GO
//             5=DDR_EN=0涉DDR 6=非法DIR编码
//
// 完成判据：dst_done == total_words（DDR 目的按 B 返回计，BRAM 目的按
// launch 提交计）。v1 不做传输中 watchdog；异常挂死由上层轮询超时暴露。
// 不支持源/目的区间重叠（v1 文档化限制）。
//============================================================================
module rv_dma #(
    parameter DDR_EN = 1,
    parameter RD_CAP = 4,
    parameter WR_CAP = 2
)(
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- 寄存器接口（SoC 截取 d_* 并窗口 qualify） ----------------
    input  wire        reg_req,      // = d_req && dma_win_hit
    input  wire        reg_we,
    input  wire [7:0]  reg_off,      // d_addr[7:0]
    input  wire [31:0] reg_wdata,
    input  wire [3:0]  reg_be,
    output wire [31:0] reg_rdata,    // 组合读 mux

    // ---------------- DDR 主口（-> rv_ddr_arb owner D） ----------------
    output wire [31:0] d_awaddr,
    output wire        d_awvalid,
    input  wire        d_awready,
    output wire [31:0] d_wdata,
    output wire [3:0]  d_wstrb,
    output wire        d_wvalid,
    input  wire        d_wready,
    input  wire [1:0]  d_bresp,
    input  wire        d_bvalid,
    output wire        d_bready,
    output wire [31:0] d_araddr,
    output wire        d_arvalid,
    input  wire        d_arready,
    input  wire [31:0] d_rdata,
    input  wire [1:0]  d_rresp,
    input  wire        d_rvalid,
    output wire        d_rready,

    // ---------------- BRAM 用户口（-> rv_bram_port_mux） ----------------
    output wire [13:0] b_addr,       // 字地址
    output wire        b_req,
    output wire        b_we,
    output wire [31:0] b_wdata,
    input  wire        b_launch,     // 组合脉冲：本拍 BRAM 口被本用户驱动
    input  wire        b_rvalid,     // 寄存脉冲：launch 下一拍 b_rdata 有效
    input  wire [31:0] b_rdata,

    // ---------------- 观测 ----------------
    output wire        busy,
    // P9: 中断脉冲（done 置位拍 OR 被拒 GO 拍；单拍，供 rv_irq_agg 锁存）
    output wire        irq_pulse
);

    //------------------------------------------------------------------------
    // 位宽常量
    //------------------------------------------------------------------------
    localparam integer FW  = $clog2(RD_CAP + 1);   // fifo 计数（0..RD_CAP）
    localparam [FW-1:0]  F_MAX  = RD_CAP;
    localparam integer WPW = $clog2(RD_CAP);       // fifo 指针
    localparam [WPW-1:0] WP_LAST = RD_CAP - 1;
    localparam [31:0] DDR_BIAS = 32'h3000_0000;   // SoC 0x4xxx -> HP0 0x1xxx（同 rv_ddr_slv）

    //------------------------------------------------------------------------
    // 配置寄存器（CFG 块独占写；busy 期间忽略写入）与状态位（ENG 块独占写）
    //------------------------------------------------------------------------
    reg  [1:0]  dir_q;
    reg  [31:0] src_q, dst_q, len_q;
    reg         done_q, err_q;
    reg  [3:0]  errcode_q;
    reg         running;

    wire cfg_we   = reg_req && reg_we && (reg_be == 4'hF);
    wire [2:0]  wi = reg_off[7:2];
    wire        go_pulse = cfg_we && (wi == 3'd0) && reg_wdata[2];

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dir_q <= 2'd0; src_q <= 32'd0; dst_q <= 32'd0; len_q <= 32'd0;
        end else if (cfg_we && !running) begin
            case (wi)
                3'd0: dir_q <= reg_wdata[1:0];
                3'd1: src_q <= reg_wdata;
                3'd2: dst_q <= reg_wdata;
                3'd3: len_q <= reg_wdata;
                default: ;
            endcase
        end
    end

    //------------------------------------------------------------------------
    // 方向译码与总量
    //------------------------------------------------------------------------
    wire        src_is_ddr  = (dir_q == 2'b00) || (dir_q == 2'b10);
    wire        dst_is_ddr  = (dir_q == 2'b01) || (dir_q == 2'b10);
    wire        src_is_bram = !src_is_ddr;
    wire        dst_is_bram = !dst_is_ddr;
    wire [31:0] total_words = len_q >> 2;

    //------------------------------------------------------------------------
    // GO 校验（优先级：DIR 编码 > DDR_EN > 对齐/零长 > 区域跨度 > 魔数页）
    //------------------------------------------------------------------------
    function ddr_span_ok(input [31:0] base, input [31:0] nbytes);
        reg [31:0] e;
        begin
            e = base + nbytes - 32'd1;
            ddr_span_ok = (base[31:28] == 4'h4) && (e >= base) && (e[31:28] == 4'h4);
        end
    endfunction

    function bram_span_ok(input [31:0] base, input [31:0] nbytes);
        reg [31:0] e;
        begin
            e = base + nbytes - 32'd1;
            bram_span_ok = (base[31:16] == 16'h0000) && (e >= base) && (e[31:16] == 16'h0000);
        end
    endfunction

    wire v_dir   = (dir_q != 2'b11);
    wire v_ddren = (DDR_EN != 0);
    wire v_len   = (len_q != 32'd0) && (len_q[1:0] == 2'b00)
                   && (src_q[1:0] == 2'b00) && (dst_q[1:0] == 2'b00);
    wire region_ok =
        (dir_q == 2'b00) ? (ddr_span_ok(src_q, len_q) && bram_span_ok(dst_q, len_q)) :
        (dir_q == 2'b01) ? (bram_span_ok(src_q, len_q) && ddr_span_ok(dst_q, len_q)) :
                           (ddr_span_ok(src_q, len_q) && ddr_span_ok(dst_q, len_q));
    // 魔数页位于 DDR 窗口起始 0x4000_0000..0x4000_0FFF：跨度只向上延伸，
    // 故仅「基址落在该页」才可能重叠
    wire magic_hit = (src_is_ddr && (src_q[31:12] == 20'h40000))
                   || (dst_is_ddr && (dst_q[31:12] == 20'h40000));
    wire val_ok = v_dir && v_ddren && v_len && region_ok && !magic_hit;

    wire [3:0] v_code = ~v_dir     ? 4'd6 :
                        ~v_ddren   ? 4'd5 :
                        ~v_len     ? 4'd1 :
                        ~region_ok ? 4'd2 : 4'd3;

    //------------------------------------------------------------------------
    // 引擎状态（单主 always 块，cache FSM 同款风格）
    //------------------------------------------------------------------------
    localparam [1:0] E_IDLE = 2'd0, E_RUN = 2'd1, E_FIN = 2'd2;
    reg [1:0] e_st;

    reg [31:0] rd_issued, rd_pushed;         // DDR 源：AR 发出 / R 入 fifo
    reg [31:0] br_rd_issued, br_rd_captured; // BRAM 源：launch / 数据捕获
    reg [31:0] wr_issued, wr_bret;           // DDR 目的：事务预留 / B 返回
    reg [31:0] dst_done;                     // 目的完成字数（统一完成判据）
    reg [31:0] bytes_done_q;
    reg [31:0] cyc_cnt;

    reg [31:0] fifo [0:RD_CAP-1];
    reg [FW-1:0]  f_cnt;
    reg [WPW-1:0] f_wp, f_rp;

    reg         w_active;                    // DDR 写事务在途（AW/W 阶段跟踪）
    reg         aw_done_q, w_done_q;
    reg [31:0]  cur_waddr, cur_wdata;
    reg [13:0]  br_wr_idx;                   // BRAM 目的写字索引

    wire run = (e_st == E_RUN);

    //------------------------------------------------------------------------
    // 事件译码（组合）
    //------------------------------------------------------------------------
    wire [31:0] f_cnt_x = {{(32-FW){1'b0}}, f_cnt};
    wire [31:0] rd_inflight  = rd_issued - rd_pushed;
    wire [31:0] br_inflight  = br_rd_issued - br_rd_captured;
    wire [31:0] wr_room_cnt  = wr_issued - wr_bret;

    // 源侧：DDR AR 门控（fifo 空间按「在途+存量」联合门控，杜绝溢出）
    wire ar_gate = run && src_is_ddr && (rd_issued < total_words)
                   && ((f_cnt_x + rd_inflight) < RD_CAP)
                   && (dst_done != total_words);
    // 源侧：BRAM 读 req 门控
    wire b_rd_gate = run && src_is_bram && (br_rd_issued < total_words)
                     && ((f_cnt_x + br_inflight) < RD_CAP)
                     && (dst_done != total_words);
    // 目的侧：DDR 写事务启动
    wire w_start = run && dst_is_ddr && !w_active && (f_cnt != 0)
                   && (wr_room_cnt < WR_CAP) && (dst_done != total_words);
    // 目的侧：BRAM 写 req
    wire b_wr_gate = run && dst_is_bram && (f_cnt != 0)
                     && (dst_done != total_words);

    wire push_ddr = run && src_is_ddr && d_rvalid && d_rready;
    wire push_bram = run && src_is_bram && b_rvalid;
    wire push_en = push_ddr || push_bram;

    wire pop_ddr = w_start;                       // 启动拍锁存 fifo 头并弹出
    wire pop_bram = run && dst_is_bram && b_launch && b_wr_gate;
    wire pop_en = pop_ddr || pop_bram;

    wire all_done = run && (dst_done == total_words);

    //------------------------------------------------------------------------
    // 输出（组合；payload 均为寄存器派生，握手间稳定）
    //------------------------------------------------------------------------
    assign busy = running;

    assign d_arvalid = ar_gate;
    // P5 fix: SoC 视图 -> HP0 视图（ar_gate 蕴含 src_is_ddr，BRAM 源时本输出为 don't-care）
    assign d_araddr  = (src_q + (rd_issued * 32'd4)) - DDR_BIAS;
    assign d_rready  = 1'b1;
    assign d_bready  = 1'b1;
    assign d_wstrb   = 4'hF;

    assign d_awvalid = run && dst_is_ddr && w_active && !aw_done_q;
    assign d_awaddr  = cur_waddr - DDR_BIAS;   // P5 fix: SoC 视图 -> HP0 视图
    assign d_wvalid  = run && dst_is_ddr && w_active && !w_done_q;
    assign d_wdata   = cur_wdata;

    wire [14:0] br_src_word = {1'b0, src_q[15:2]} + {1'b0, br_rd_issued[13:0]};
    wire [14:0] br_dst_word = {1'b0, dst_q[15:2]} + {1'b0, br_wr_idx};

    assign b_req   = b_rd_gate || b_wr_gate;
    assign b_we    = run && dst_is_bram;
    assign b_addr  = src_is_bram ? br_src_word[13:0] : br_dst_word[13:0];
    assign b_wdata = fifo[f_rp];                  // fifo 头；req 保持期间稳定

    //------------------------------------------------------------------------
    // 寄存器读 mux（组合）
    //------------------------------------------------------------------------
    assign reg_rdata =
        (wi == 3'd0) ? {29'd0, dir_q, 1'b0} :
        (wi == 3'd1) ? src_q :
        (wi == 3'd2) ? dst_q :
        (wi == 3'd3) ? len_q :
        // STATUS 布局: [7:4]=err_code [3]=0 [2]=err [1]=done(粘滞) [0]=busy
        (wi == 3'd4) ? {24'd0, errcode_q, 1'b0, err_q, done_q, running} :
        (wi == 3'd5) ? cyc_cnt :
        (wi == 3'd6) ? bytes_done_q :
                       32'd0;

    //------------------------------------------------------------------------
    // 引擎主时序块
    //------------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            e_st <= E_IDLE;  running <= 1'b0;
            done_q <= 1'b0;  err_q <= 1'b0;  errcode_q <= 4'd0;
            rd_issued <= 0; rd_pushed <= 0;
            br_rd_issued <= 0; br_rd_captured <= 0;
            wr_issued <= 0; wr_bret <= 0;
            dst_done <= 0; bytes_done_q <= 0; cyc_cnt <= 0;
            f_cnt <= 0; f_wp <= 0; f_rp <= 0;
            w_active <= 1'b0; aw_done_q <= 1'b0; w_done_q <= 1'b0;
            cur_waddr <= 0; cur_wdata <= 0; br_wr_idx <= 0;
        end else begin
            //------------------------------------------------------------------
            // GO 处理（最高优先级）
            //------------------------------------------------------------------
            if (go_pulse) begin
                if (running) begin
                    err_q <= 1'b1; errcode_q <= 4'd4;
                end else if (!val_ok) begin
                    // P5 fix (done_clear_on_go): 方案寄存器表规定 done 粘滞「下次 GO 清除」
                    // ——失败 GO 同样要清 done，否则上次成功传输的陈旧 done 会混入读回
                    // （实测 T7 STATUS=0x16 vs 期望 0x14）。
                    err_q <= 1'b1; errcode_q <= v_code; done_q <= 1'b0;
                end else begin
                    running <= 1'b1; e_st <= E_RUN;
                    done_q <= 1'b0; err_q <= 1'b0; errcode_q <= 4'd0;
                    rd_issued <= 0; rd_pushed <= 0;
                    br_rd_issued <= 0; br_rd_captured <= 0;
                    wr_issued <= 0; wr_bret <= 0;
                    dst_done <= 0; bytes_done_q <= 0; cyc_cnt <= 0;
                    f_cnt <= 0; f_wp <= 0; f_rp <= 0;
                    w_active <= 1'b0; aw_done_q <= 1'b0; w_done_q <= 1'b0;
                    cur_waddr <= 0; cur_wdata <= 0; br_wr_idx <= 0;
                end
            end
            //------------------------------------------------------------------
            // P5 fix (go_start_guard): 事件处理不再与 go_pulse 互斥——此前 busy-GO /
            // 错误 GO 拍经 else 分支吞掉当拍全部引擎事件（实测漏计 AR 握手、丢 R 捕获
            // 与 B 返回）。仅「GO 被接受启动」拍跳过事件处理：该拍 e_st 尚为 E_IDLE，
            // default 分支会把 e_st 写回 IDLE 与启动冲突；其余 GO 情形照常穿透。
            //------------------------------------------------------------------
            if (!(go_pulse && !running && val_ok)) begin
                case (e_st)
                    E_RUN: begin
                        // --- 源侧：DDR AR 发出计数 ---
                        if (ar_gate && d_arready)
                            rd_issued <= rd_issued + 32'd1;
                        // --- 源侧：BRAM 读 launch 计数 ---
                        if (b_launch && run && src_is_bram)
                            br_rd_issued <= br_rd_issued + 32'd1;
                        // --- fifo 入队 ---
                        if (push_en) begin
                            fifo[f_wp] <= push_ddr ? d_rdata : b_rdata;
                            f_wp <= (f_wp == WP_LAST) ? {WPW{1'b0}} : f_wp + 1'b1;
                        end
                        // P5 fix: DDR 源 R 捕获入 fifo 时递增 rd_pushed——此前漏写，
                        // rd_inflight=rd_issued-rd_pushed 只增不减，发满 RD_CAP 笔 AR
                        // 后 ar_gate 联合门控永久封死（现象：每笔传输恰好完成 4 字）。
                        if (push_ddr) rd_pushed <= rd_pushed + 32'd1;
                        // --- fifo 出队（DDR 写启动锁存 / BRAM 写 launch） ---
                        if (pop_en) begin
                            f_rp <= (f_rp == WP_LAST) ? {WPW{1'b0}} : f_rp + 1'b1;
                        end
                        if (pop_ddr) begin
                            cur_wdata <= fifo[f_rp];
                            cur_waddr <= dst_q + (wr_issued * 32'd4);
                            wr_issued <= wr_issued + 32'd1;
                            w_active  <= 1'b1;
                            aw_done_q <= 1'b0;
                            w_done_q  <= 1'b0;
                        end
                        if (pop_bram) begin
                            dst_done <= dst_done + 32'd1;
                            bytes_done_q <= bytes_done_q + 32'd4;
                            br_wr_idx <= br_wr_idx + 14'd1;
                        end
                        // --- fifo 计数（同拍进出相消） ---
                        case ({push_en, pop_en})
                            2'b10: f_cnt <= f_cnt + 1'b1;
                            2'b01: f_cnt <= f_cnt - 1'b1;
                            default: ;
                        endcase
                        // --- DDR 写事务阶段跟踪 ---
                        if (w_active) begin
                            if (d_awvalid && d_awready) aw_done_q <= 1'b1;
                            if (d_wvalid  && d_wready)  w_done_q  <= 1'b1;
                            if ((aw_done_q | (d_awvalid && d_awready)) &&
                                (w_done_q  | (d_wvalid  && d_wready)))
                                w_active <= 1'b0;
                        end
                        // --- B 返回收集（DDR 目的完成计数） ---
                        if (run && dst_is_ddr && d_bvalid && d_bready) begin
                            wr_bret <= wr_bret + 32'd1;
                            dst_done <= dst_done + 32'd1;
                            bytes_done_q <= bytes_done_q + 32'd4;
                        end
                        // --- BRAM 读数据捕获入队已在 push_en 覆盖 ---
                        if (push_bram)
                            br_rd_captured <= br_rd_captured + 32'd1;
                        // --- 周期计数与完成判定 ---
                        cyc_cnt <= cyc_cnt + 32'd1;
                        if (all_done) e_st <= E_FIN;
                    end
                    E_FIN: begin
                        done_q <= 1'b1;
                        running <= 1'b0;
                        e_st <= E_IDLE;
                    end
                    default: e_st <= E_IDLE;
                endcase
            end
        end
    end

    //------------------------------------------------------------------------
    // P9: 中断脉冲抽取——done 置位 = E_FIN 拍；err 置位 = 被拒 GO 拍
    //   （busy-GO err_code=4 / 参数非法 v_code）。两分支均单拍。
    //------------------------------------------------------------------------
    wire dma_done_set = (e_st == E_FIN);
    wire dma_err_set  = go_pulse && (running || !val_ok);
    assign irq_pulse  = dma_done_set | dma_err_set;

    //------------------------------------------------------------------------
    // 仿真防护（合成时剔除）
    //------------------------------------------------------------------------
    // synopsys translate_off
    always @(posedge clk) begin
        if (rst_n && run) begin
            if (push_en && !pop_en && f_cnt == F_MAX)
                $display("[DMA %t] ERROR: fifo overflow", $time);
            if (push_en &&  pop_en && f_cnt == 0)
                $display("[DMA %t] ERROR: fifo underflow", $time);
        end
    end
    // synopsys translate_on

endmodule