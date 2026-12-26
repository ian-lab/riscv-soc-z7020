//============================================================================
// rv_cnn.v - P6 int8 CNN 推理加速器（MNIST 两层卷积网，硬布线拓扑）
//
// 形态（docs/P6_CNN_PLAN.md §3）：
//   * 寄存器窗口 0xF000_0080..0x00FF（misc 页空闲区）。SoC 在 d_* 层做窗口
//     命中拦截（仿 cache-maint/DMA 先例），本模块只观察被 qualify 后的信号，
//     无独立握手：读为组合 mux，写为单拍采样。
//   * 自包含引擎：私有 wmem（权重+bias blob，2,304 字）＋ amem（激活，4,096 字），
//     Vivado 推断 BRAM；无外部存储端口、无总线主口，不触碰主 BRAM/cache/DDR。
//   * 单 MAC/拍流水线：寄存读双存储＋一拍预取（第 k 拍呈现 tap k+1 地址、
//     乘加 tap k 数据），稳态 1 MAC/cycle。lane/validity 用一拍延迟寄存器对齐。
//   * 逐位一致纪律：严格按 sw/apps/cnn_infer.c 累加顺序与整数位宽（int32 串行
//     累加，不做并行加法树），rshift_round=(x+(1<<(s-1)))>>>s，conv 后 ReLU 钳位
//     [0,127]，FC 不钳位。黄金＝P8b 板级实测 SW 输出（docs/cnn_mnist_fpga.md §3）。
//   * 隐式 padding：conv 边界 tap 按坐标有效性 mux 为 0，不实化 pad buffer。
//   * 输入量化预移位（px>>1）由 CPU 侧完成；IN_BUF 语义＝已就绪 int8 激活。
//   * 计数器过冲落点均在本阵列邻接区内（已逐一核算），数据不被消费，仅防 OOB。
//
// 寄存器映射（reg_off = d_addr[7:0]，基址 0x80；详见方案 §3.2）：
//   0x80 CTRL    W: [0]=GO [1]=CLR_IN [2]=CLR_WT（勿组合位）；R: 0
//   0x84 STATUS  R: [0]busy [1]done(粘滞,下次GO清) [2]err [7:4]err_code
//   0x88 CYCLES  R: 引擎活动周期数（RUN 递增，done 后冻结）
//   0x8C IN_CNT  R: 输入缓冲已灌字节数（0..784）
//   0x90 IN_DATA W: 每字追加 4 像素（LSB first）；busy 忽略；溢出忽略
//   0x94 WT_CNT  R: 权重 blob 已灌字节数（0..9200）
//   0x98 WT_DATA W: 每字追加 4 字节（LSB first）；busy 忽略；溢出忽略
//   0x9C DBG_PTR R/W: [13]=0 amem / 1 wmem, [12:0]=字偏移
//   0xA0 DBG_RDATA R: DBG_PTR 处 32 位读（busy 返 0；写指针后隔 >=1 拍再读）
//   0xA4..0xC8 LOGIT[0..9] R: int32 logits（done 后有效，logit_q 镜像）
//   err_code: 1=输入未灌满(IN_CNT!=784) 2=权重未灌满(WT_CNT!=9200)
//             3=busy中GO 4=流式寄存器非全字写(be!=4'hF)
//
// 权重 blob 布局（9,200 B，wmem 内字节偏移）：
//   w1@0x0000(72) b1@0x0048(32) w2@0x0068(1152) b2@0x04E8(64)
//   w3@0x0528(7840) b3@0x23C8(40)；bias 偏移全部字对齐
// amem 激活布局（字节偏移）：
//   IN_BUF@0x0000(784) A1@0x0400(6272) P1@0x2100(1568)
//   A2@0x2800(3136) P2@0x3500(784) LG@0x3900(40)
//
// 周期预算：~332K cycles/image ≈ 6.6 ms @50MHz（对软件基线 4,706,769 加速 ~14x）。
//============================================================================
module rv_cnn (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- 寄存器接口（SoC 截取 d_* 并窗口 qualify） ----------------
    input  wire        reg_req,      // = d_req && cnn_win_hit（单拍脉冲语义）
    input  wire        reg_we,
    input  wire [7:0]  reg_off,
    input  wire [31:0] reg_wdata,
    input  wire [3:0]  reg_be,
    output wire [31:0] reg_rdata     // 组合读 mux
);

    //------------------------------------------------------------------------
    // 量化常量（源自 sw/apps/cnn_weights.h defines；推导见方案 §2）
    // SH_C2/RND_C2 由 FASHION_MODEL 宏选择（P8：默认 MNIST=9/256，宏开启=时尚 7/64）
    //------------------------------------------------------------------------
    localparam integer SH_C1 = 9;                 // (SW1+INPUT_SHIFT)-SA1 = 6+8-5
    `ifdef FASHION_MODEL
    localparam integer SH_C2 = 7;                 // Fashion: (SW2+SA1)-SA2 = 6+5-4
    `else
    localparam integer SH_C2 = 9;                 // (SW2+SA1)-SA2       = 7+5-3
    `endif
    localparam integer SH_C3 = 7;                 // (SW3+SA2)-SA3       = 7+3-3
    localparam integer SH_P  = 2;                 // avgpool rshift_round(s,2)
    localparam signed [31:0] RND_C1 = 32'sd256;   // 1<<(SH_C1-1)
    `ifdef FASHION_MODEL
    localparam signed [31:0] RND_C2 = 32'sd64;    // 1<<(SH_C2-1), SH_C2=7
    `else
    localparam signed [31:0] RND_C2 = 32'sd256;   // 1<<(SH_C2-1)
    `endif
    localparam signed [31:0] RND_C3 = 32'sd64;    // 1<<(SH_C3-1)
    localparam signed [31:0] RND_P  = 32'sd2;     // 1<<(SH_P-1)

    //------------------------------------------------------------------------
    // 存储几何与区域偏移
    //------------------------------------------------------------------------
    localparam integer W_WORDS = 2304;            // wmem: 9,216 B >= blob 9,200 B
    localparam integer A_WORDS = 4096;            // amem: 16 KB
    localparam integer IN_TOTAL = 784;            // 输入字节数
    localparam integer WT_TOTAL = 9200;           // 权重 blob 字节数

    // 权重 blob 区偏移（wmem 内字节）
    localparam [13:0] WB_W1 = 14'h0000;
    localparam [13:0] WB_B1 = 14'h0048;
    localparam [13:0] WB_W2 = 14'h0068;
    localparam [13:0] WB_B2 = 14'h04E8;
    localparam [13:0] WB_W3 = 14'h0528;
    localparam [13:0] WB_B3 = 14'h23C8;
    localparam [11:0] BX_B1 = 12'd18;             // WB_B1>>2
    localparam [11:0] BX_B2 = 12'd314;            // WB_B2>>2
    localparam [11:0] BX_B3 = 12'd2290;           // WB_B3>>2

    // amem 区偏移（字节）
    localparam [13:0] AB_IN = 14'h0000;
    localparam [13:0] AB_A1 = 14'h0400;
    localparam [13:0] AB_P1 = 14'h2100;
    localparam [13:0] AB_A2 = 14'h2800;
    localparam [13:0] AB_P2 = 14'h3500;
    localparam [13:0] AB_LG = 14'h3900;

    //------------------------------------------------------------------------
    // 寄存器译码与控制
    //------------------------------------------------------------------------
    wire        cfg_we = reg_req && reg_we && (reg_be == 4'hF);
    wire [7:0]  roff   = reg_off;

    wire        wr_ctrl = cfg_we && (roff == 8'h80);
    wire        wr_indt = cfg_we && (roff == 8'h90);
    wire        wr_wtdt = cfg_we && (roff == 8'h98);
    wire        wr_dbgp = cfg_we && (roff == 8'h9C);

    wire        go_bit  = wr_ctrl && reg_wdata[0];
    wire        clr_in  = wr_ctrl && reg_wdata[1] && !reg_wdata[0];
    wire        clr_wt  = wr_ctrl && reg_wdata[2] && !reg_wdata[0];

    // 流式寄存器非全字写 -> err 4（计数不变；cfg_we 已滤 be，故单独检测）
    wire        any_we    = reg_req && reg_we;
    wire        strm_err4 = ((any_we && (roff == 8'h90)) ||
                            (any_we && (roff == 8'h98))) && (reg_be != 4'hF);

    reg         running;
    reg         done_q, err_q;
    reg [3:0]   errcode_q;
    reg [31:0]  cycles_q;
    reg [15:0]  in_cnt, wt_cnt;
    reg [13:0]  dbg_ptr_q;

    wire go_ok = go_bit && !running && (in_cnt == IN_TOTAL) && (wt_cnt == WT_TOTAL);
    wire in_app = wr_indt && !running && (in_cnt < IN_TOTAL);
    wire wt_app = wr_wtdt && !running && (wt_cnt < WT_TOTAL);

    // FSM 完成脉冲（FC 末类 EPI 拍）——done/running 的唯一置位来源之一
    wire fsm_done_pulse;

    //------------------------------------------------------------------------
    // 控制块：状态位 / 计数 / GO 校验（优先级 busy(3) > 输入(1) > 权重(2)）
    //------------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            running    <= 1'b0;
            done_q     <= 1'b0;
            err_q      <= 1'b0;
            errcode_q  <= 4'd0;
            cycles_q   <= 32'd0;
            in_cnt     <= 16'd0;
            wt_cnt     <= 16'd0;
            dbg_ptr_q  <= 14'd0;
        end else begin
            // ---- GO / 错误记录 ----
            if (go_bit) begin
                if (running) begin
                    err_q <= 1'b1; errcode_q <= 4'd3;
                end else if (in_cnt != IN_TOTAL) begin
                    err_q <= 1'b1; errcode_q <= 4'd1;
                end else if (wt_cnt != WT_TOTAL) begin
                    err_q <= 1'b1; errcode_q <= 4'd2;
                end else begin
                    running   <= 1'b1;
                    done_q    <= 1'b0;
                    err_q     <= 1'b0;
                    errcode_q <= 4'd0;
                    cycles_q  <= 32'd0;
                end
            end else if (strm_err4 && !running) begin
                err_q <= 1'b1; errcode_q <= 4'd4;
            end else if (fsm_done_pulse) begin
                done_q <= 1'b1;
                running <= 1'b0;
            end

            // ---- 流式灌入计数 ----
            if (in_app)  in_cnt <= in_cnt + 16'd4;
            if (wt_app)  wt_cnt <= wt_cnt + 16'd4;
            // ---- CLR ----
            if (clr_in && !running) in_cnt <= 16'd0;
            if (clr_wt && !running) wt_cnt <= 16'd0;

            // ---- DBG 指针 ----
            if (wr_dbgp) dbg_ptr_q <= reg_wdata[13:0];

            // ---- CYCLES（done 拍仍 +1，确定性无碍）----
            if (go_ok)          cycles_q <= 32'd0;
            else if (running)   cycles_q <= cycles_q + 32'd1;
        end
    end

    //------------------------------------------------------------------------
    // 私有存储：wmem（权重+bias）/ amem（激活）
    //   写口：wmem 仅 WT_DATA 流式灌入；amem = 引擎 store（run 中）XOR 流式灌入（idle）
    //   读口：寄存读；run 中由引擎驱动，idle 时常驻呈现 DBG 窥探地址（钳位防 OOB）
    //   阵列不复位（太大）；复位后计数清零，强制重灌后才可用（安全纪律）
    //------------------------------------------------------------------------
    reg [31:0] wmem [0:W_WORDS-1];
    reg [31:0] amem [0:A_WORDS-1];



    reg [11:0] w_rd_a, a_rd_a;
    reg [31:0] w_rdata, a_rdata;

    wire [11:0] dbg_word_raw = dbg_ptr_q[12:0];
    wire        dbg_selw     = dbg_ptr_q[13];
    wire [11:0] dbg_word_a = (dbg_word_raw < A_WORDS) ? dbg_word_raw : 12'd0;
    wire [11:0] dbg_word_w = (dbg_word_raw < W_WORDS) ? dbg_word_raw : 12'd0;

    // 引擎读地址（组合，见 FSM 节）
    wire [11:0] eng_w_addr, eng_a_addr;

    always @(*) begin
        if (running) begin
            w_rd_a = eng_w_addr;
            a_rd_a = eng_a_addr;
        end else begin
            w_rd_a = dbg_selw ? dbg_word_w : dbg_word_a;
            a_rd_a = dbg_word_a;
        end
    end

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_rdata <= 32'd0;
            a_rdata <= 32'd0;
        end else begin
            w_rdata <= wmem[w_rd_a];
            a_rdata <= amem[a_rd_a];
        end
    end

    // ---- 写口（每阵列单 always 块，避免多驱动）----
    wire        eng_we;
    reg  [11:0] eng_wa;
    reg  [31:0] eng_wd;
    reg  [3:0]  eng_be;

    always @(posedge clk) begin
        if (wt_app) wmem[wt_cnt[13:2]] <= reg_wdata;
    end

    always @(posedge clk) begin
        if (in_app) begin
            amem[in_cnt[13:2]] <= reg_wdata;
        end else if (eng_we) begin
            if (eng_be[0]) amem[eng_wa][7:0]   <= eng_wd[7:0];
            if (eng_be[1]) amem[eng_wa][15:8]  <= eng_wd[15:8];
            if (eng_be[2]) amem[eng_wa][23:16] <= eng_wd[23:16];
            if (eng_be[3]) amem[eng_wa][31:24] <= eng_wd[31:24];
        end
    end

    //------------------------------------------------------------------------
    // 操作数提取与一拍对齐（lane/validity 延迟寄存器对齐预取数据流）
    //------------------------------------------------------------------------
    function [7:0] lane_byte(input [31:0] w, input [1:0] l);
        begin
            case (l)
                2'd0:    lane_byte = w[7:0];
                2'd1:    lane_byte = w[15:8];
                2'd2:    lane_byte = w[23:16];
                default: lane_byte = w[31:24];
            endcase
        end
    endfunction

    function signed [31:0] sx8(input [7:0] b);
        begin
            sx8 = {{24{b[7]}}, b};
        end
    endfunction

    //------------------------------------------------------------------------
    // 运行 FSM：状态 / 相位 / 循环计数器 / 累加器
    //------------------------------------------------------------------------
    localparam [2:0] S_IDLE = 3'd0, S_C1 = 3'd1, S_P1 = 3'd2,
                     S_C2 = 3'd3, S_P2 = 3'd4, S_FC = 3'd5, S_DONE = 3'd6;
    reg [2:0] st;
    reg [1:0] ph;          // 0=BIAS/init  1=MAC/ACC  2=EPI(store)
    reg [9:0] mc;          // MAC 子周期计数（0..N；mc=0 消费 bias）
    reg signed [31:0] acc;

    reg [3:0] f1;                  // conv1: 8 filters
    reg [4:0] oy1, ox1;            // 0..27
    reg [1:0] ky1, kx1;
    reg [4:0] f2, oy2, ox2;        // conv2: 16 filters x 14x14
    reg [2:0] c2, ky2, kx2;
    reg [3:0] f3;                  // fc: 10 classes
    reg [9:0] i3;
    reg [3:0] fp, oyp, oxp;        // pool1: 8ch -> 14x14
    reg [2:0] jp;              // 0..4
    reg [3:0] fq, oyq, oxq;        // pool2: 16ch -> 7x7
    reg [2:0] jq;              // 0..4

    reg signed [31:0] logit_q [0:9];
    integer li;

    //------------------------------------------------------------------------
    // 当前 tap 位置 -> 权重/激活字节指针、有效性（组合）
    //------------------------------------------------------------------------
    // conv1 坐标（隐式 padding：越界 tap 操作数 mux 为 0）
    wire [5:0] c1_sy = {1'd0, oy1} + {4'd0, ky1};
    wire [5:0] c1_sx = {1'd0, ox1} + {4'd0, kx1};
    wire       c1_vy = (c1_sy >= 6'd1) && (c1_sy <= 6'd28);
    wire       c1_vx = (c1_sx >= 6'd1) && (c1_sx <= 6'd28);
    wire [5:0] c1_iy = c1_vy ? (c1_sy - 6'd1) : 6'd0;
    wire [5:0] c1_ix = c1_vx ? (c1_sx - 6'd1) : 6'd0;
    wire [13:0] c1_aptr = AB_IN + c1_iy*28 + c1_ix;

    // conv2 坐标
    wire [5:0] c2_sy = {1'd0, oy2} + {4'd0, ky2};
    wire [5:0] c2_sx = {1'd0, ox2} + {4'd0, kx2};
    wire       c2_vy = (c2_sy >= 6'd1) && (c2_sy <= 6'd14);
    wire       c2_vx = (c2_sx >= 6'd1) && (c2_sx <= 6'd14);
    wire [5:0] c2_iy = c2_vy ? (c2_sy - 6'd1) : 6'd0;
    wire [5:0] c2_ix = c2_vx ? (c2_sx - 6'd1) : 6'd0;
    wire [13:0] c2_k = c2*9 + ky2*3 + kx2;              // 线性 tap 序 0..71
    wire [13:0] c2_aptr = AB_P1 + c2*196 + c2_iy*14 + c2_ix;

    // pool / fc 指针
    wire [13:0] p1_rptr = AB_A1 + fp*784 + (oyp*2 + jp[1])*28 + (oxp*2 + jp[0]);
    wire [13:0] p2_rptr = AB_A2 + fq*196 + (oyq*2 + jq[1])*14 + (oxq*2 + jq[0]);
    wire [13:0] fc_wptr = WB_W3 + f3*784 + i3;
    wire [13:0] fc_aptr = AB_P2 + i3;
    wire [13:0] c1_wptr = WB_W1 + f1*9 + ky1*3 + kx1;
    wire [13:0] c2_wptr = WB_W2 + f2*72 + c2_k;

    reg [13:0] cur_w_ptr;
    reg [13:0] cur_a_ptr;
    reg        cur_a_valid;

    always @(*) begin
        cur_w_ptr   = 14'd0;
        cur_a_ptr   = 14'd0;
        cur_a_valid = 1'b1;
        case (st)
            S_C1: begin
                cur_w_ptr   = c1_wptr;
                cur_a_ptr   = c1_aptr;
                cur_a_valid = c1_vy && c1_vx;
            end
            S_P1: begin
                cur_w_ptr   = 14'd0;
                cur_a_ptr   = p1_rptr;
                cur_a_valid = 1'b1;
            end
            S_C2: begin
                cur_w_ptr   = c2_wptr;
                cur_a_ptr   = c2_aptr;
                cur_a_valid = c2_vy && c2_vx;
            end
            S_P2: begin
                cur_w_ptr   = 14'd0;
                cur_a_ptr   = p2_rptr;
                cur_a_valid = 1'b1;
            end
            S_FC: begin
                cur_w_ptr   = fc_wptr;
                cur_a_ptr   = fc_aptr;
                cur_a_valid = 1'b1;
            end
            default: begin
                cur_w_ptr   = 14'd0;
                cur_a_ptr   = 14'd0;
                cur_a_valid = 1'b1;
            end
        endcase
    end

    // lane/validity 一拍延迟（与寄存读数据流对齐）
    reg [1:0] w_lane_d, a_lane_d;
    reg       a_valid_d;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            w_lane_d <= 2'd0;
            a_lane_d <= 2'd0;
            a_valid_d <= 1'b0;
        end else begin
            w_lane_d  <= cur_w_ptr[1:0];
            a_lane_d  <= cur_a_ptr[1:0];
            a_valid_d <= cur_a_valid;
        end
    end

    wire [7:0] w_byte_d = lane_byte(w_rdata, w_lane_d);
    wire [7:0] a_byte_d = lane_byte(a_rdata, a_lane_d);
    wire signed [31:0] a_signed = a_valid_d ? sx8(a_byte_d) : 32'sd0;
    wire signed [31:0] prod_now = sx8(w_byte_d) * a_signed;  // F11: masked act

    // bias 相位权重口改呈 bias 字地址
    wire bias_phase = running && (ph == 2'd0) &&
                      ((st == S_C1) || (st == S_C2) || (st == S_FC));
    wire [11:0] bias_word_addr = (st == S_C1) ? (BX_B1 + {8'd0, f1}) :
                                        (st == S_C2) ? (BX_B2 + {7'd0, f2}) :
                                                              (BX_B3 + {8'd0, f3});
    assign eng_w_addr = bias_phase ? bias_word_addr : cur_w_ptr[13:2];
    assign eng_a_addr = cur_a_ptr[13:2];

    //------------------------------------------------------------------------
    // 运行 FSM 主体
    //   MAC 流水约定：BIAS 拍呈 bias 字地址；MAC 第 mc 拍消费上一拍地址的数据
    //   （mc=0 消费 bias，mc=k 消费 tap k-1），同拍呈现 tap mc 地址并推进位置计数。
    //   每输出像素 = 1(BIAS) + (N+1)(MAC) + 1(EPI) 拍；pool = 1+4+1 拍。
    //------------------------------------------------------------------------
    assign fsm_done_pulse = running && (st == S_FC) && (ph == 2'd2) && (f3 == 4'd9);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st <= S_IDLE; ph <= 2'd0; mc <= 10'd0; acc <= 32'sd0;
            f1 <= 4'd0; oy1 <= 5'd0; ox1 <= 5'd0; ky1 <= 2'd0; kx1 <= 2'd0;
            f2 <= 5'd0; oy2 <= 4'd0; ox2 <= 4'd0;
            c2 <= 3'd0; ky2 <= 2'd0; kx2 <= 2'd0;
            f3 <= 4'd0; i3 <= 10'd0;
            fp <= 4'd0; oyp <= 4'd0; oxp <= 4'd0; jp <= 3'd0;
            fq <= 4'd0; oyq <= 3'd0; oxq <= 3'd0; jq <= 3'd0;
            for (li = 0; li < 10; li = li + 1) logit_q[li] <= 32'sd0;
        end else if (go_ok) begin
            // GO 被接受：初始化进入 CONV1
            st <= S_C1; ph <= 2'd0; mc <= 10'd0; acc <= 32'sd0;
            f1 <= 4'd0; oy1 <= 5'd0; ox1 <= 5'd0;
            f2 <= 5'd0; oy2 <= 4'd0; ox2 <= 4'd0;
            f3 <= 4'd0; i3 <= 10'd0;
            fp <= 4'd0; oyp <= 4'd0; oxp <= 4'd0;
            fq <= 4'd0; oyq <= 3'd0; oxq <= 3'd0;
        end else if (running) begin
            case (st)
                // ---------------- CONV1：8 filters x 28x28，9 taps ----------------
                S_C1: begin
                    case (ph)
                        2'd0: begin
                            ky1 <= 2'd0; kx1 <= 2'd0;
                            ph  <= 2'd1;
                        end
                        2'd1: begin
                            if (mc == 10'd0) acc <= $signed(w_rdata);
                            else             acc <= acc + prod_now;
                            if (kx1 == 2'd2) begin
                                kx1 <= 2'd0;
                                if (ky1 == 2'd2) ky1 <= 2'd0;
                                else             ky1 <= ky1 + 2'd1;
                            end else begin
                                kx1 <= kx1 + 2'd1;
                            end
                            mc <= mc + 10'd1;
                            if (mc == 10'd9) begin
                                ph <= 2'd2;
                                mc <= 10'd0;
                            end
                        end
                        2'd2: begin
                            if (ox1 != 5'd27) begin
                                ox1 <= ox1 + 5'd1;
                            end else if (oy1 != 5'd27) begin
                                ox1 <= 5'd0;
                                oy1 <= oy1 + 5'd1;
                            end else begin
                                ox1 <= 5'd0;
                                oy1 <= 5'd0;
                                if (f1 != 4'd7) begin
                                    f1 <= f1 + 4'd1;
                                end else begin
                                    st <= S_P1;
                                    fp <= 4'd0; oyp <= 4'd0; oxp <= 4'd0; jp <= 3'd0;
                                end
                            end
                            ph <= 2'd0;
                        end
                    endcase
                end
                // ---------------- POOL1：8ch 28x28 -> 14x14（sum>>2 舍入）--------
                S_P1: begin
                    case (ph)
                        2'd0: begin
                            jp <= 3'd1;
                            ph <= 2'd1;
                        end
                        2'd1: begin
                            if (jp == 3'd1) acc <= sx8(a_byte_d);
                            else            acc <= acc + sx8(a_byte_d);
                            if (jp == 3'd4) begin
                                ph <= 2'd2;
                            end else begin
                                jp <= jp + 3'd1;
                            end
                        end
                        2'd2: begin
                            if (oxp != 4'd13) begin
                                oxp <= oxp + 4'd1;
                            end else if (oyp != 4'd13) begin
                                oxp <= 4'd0;
                                oyp <= oyp + 4'd1;
                            end else begin
                                oxp <= 4'd0;
                                oyp <= 4'd0;
                                if (fp != 4'd7) begin
                                    fp <= fp + 4'd1;
                                end else begin
                                    st <= S_C2;
                                    f2 <= 5'd0; oy2 <= 4'd0; ox2 <= 4'd0;
                                end
                            end
                            ph <= 2'd0;
                        end
                    endcase
                end
                // ---------------- CONV2：16 filters x 8ch x 14x14，72 taps -------
                S_C2: begin
                    case (ph)
                        2'd0: begin
                            c2 <= 3'd0; ky2 <= 2'd0; kx2 <= 2'd0;
                            ph <= 2'd1;
                        end
                        2'd1: begin
                            if (mc == 10'd0) acc <= $signed(w_rdata);
                            else             acc <= acc + prod_now;
                            if (kx2 == 2'd2) begin
                                kx2 <= 2'd0;
                                if (ky2 == 2'd2) begin
                                    ky2 <= 2'd0;
                                    if (c2 == 3'd7) c2 <= 3'd0;
                                    else            c2 <= c2 + 3'd1;
                                end
                                else               ky2 <= ky2 + 2'd1;
                            end else begin
                                kx2 <= kx2 + 2'd1;
                            end
                            mc <= mc + 10'd1;
                            if (mc == 10'd72) begin
                                ph <= 2'd2;
                                mc <= 10'd0;
                            end
                        end
                        2'd2: begin
                            if (ox2 != 4'd13) begin
                                ox2 <= ox2 + 4'd1;
                            end else if (oy2 != 4'd13) begin
                                ox2 <= 4'd0;
                                oy2 <= oy2 + 4'd1;
                            end else begin
                                ox2 <= 4'd0;
                                oy2 <= 4'd0;
                                if (f2 != 5'd15) begin
                                    f2 <= f2 + 5'd1;
                                end else begin
                                    st <= S_P2;
                                    fq <= 4'd0; oyq <= 3'd0; oxq <= 3'd0; jq <= 3'd0;
                                end
                            end
                            ph <= 2'd0;
                        end
                    endcase
                end
                // ---------------- POOL2：16ch 14x14 -> 7x7 ------------------------
                S_P2: begin
                    case (ph)
                        2'd0: begin
                            jq <= 3'd1;
                            ph <= 2'd1;
                        end
                        2'd1: begin
                            if (jq == 3'd1) acc <= sx8(a_byte_d);
                            else            acc <= acc + sx8(a_byte_d);
                            if (jq == 3'd4) begin
                                ph <= 2'd2;
                            end else begin
                                jq <= jq + 3'd1;
                            end
                        end
                        2'd2: begin
                            if (oxq != 3'd6) begin
                                oxq <= oxq + 3'd1;
                            end else if (oyq != 3'd6) begin
                                oxq <= 3'd0;
                                oyq <= oyq + 3'd1;
                            end else begin
                                oxq <= 3'd0;
                                oyq <= 3'd0;
                                if (fq != 4'd15) begin
                                    fq <= fq + 4'd1;
                                end else begin
                                    st <= S_FC;
                                    f3 <= 4'd0; i3 <= 10'd0;
                                end
                            end
                            ph <= 2'd0;
                        end
                    endcase
                end
                // ---------------- FC：784 -> 10（不钳位）---------------------------
                S_FC: begin
                    case (ph)
                        2'd0: begin
                            i3 <= 10'd0;
                            ph <= 2'd1;
                        end
                        2'd1: begin
                            if (mc == 10'd0) acc <= $signed(w_rdata);
                            else             acc <= acc + prod_now;
                            i3 <= i3 + 10'd1;
                            mc <= mc + 10'd1;
                            if (mc == 10'd784) begin
                                ph <= 2'd2;
                                mc <= 10'd0;
                            end
                        end
                        2'd2: begin
                            logit_q[f3] <= (acc + RND_C3) >>> SH_C3;
                            if (f3 != 4'd9) begin
                                f3 <= f3 + 4'd1;
                            end else begin
                                st <= S_DONE;
                            end
                            ph <= 2'd0;
                        end
                    endcase
                end
                default: begin
                    st <= S_IDLE;
                    ph <= 2'd0;
                end
            endcase
        end else begin
            st <= S_IDLE;
            ph <= 2'd0;
        end
    end

    //------------------------------------------------------------------------
    // EPI 结果计算与引擎 store 通路（组合；写于 EPI 拍末提交）
    //------------------------------------------------------------------------
    wire signed [31:0] res_c1 = (acc + RND_C1) >>> SH_C1;
    wire signed [31:0] val_c1 = (res_c1 < 32'sd0)   ? 32'sd0 :
                               ((res_c1 > 32'sd127) ? 32'sd127 : res_c1);
    wire signed [31:0] res_c2 = (acc + RND_C2) >>> SH_C2;
    wire signed [31:0] val_c2 = (res_c2 < 32'sd0)   ? 32'sd0 :
                               ((res_c2 > 32'sd127) ? 32'sd127 : res_c2);
    wire signed [31:0] res_p1 = (acc + RND_P) >>> SH_P;
    wire signed [31:0] res_p2 = (acc + RND_P) >>> SH_P;
    wire signed [31:0] res_fc = (acc + RND_C3) >>> SH_C3;

    wire [13:0] out_a1 = AB_A1 + f1*784 + oy1*28 + ox1;
    wire [13:0] out_p1 = AB_P1 + fp*196 + oyp*14 + oxp;
    wire [13:0] out_a2 = AB_A2 + f2*196 + oy2*14 + ox2;
    wire [13:0] out_p2 = AB_P2 + fq*49 + oyq*7 + oxq;
    wire [13:0] out_lg = AB_LG + f3*4;

    assign eng_we = running && (ph == 2'd2) && (st != S_IDLE) && (st != S_DONE);

    always @(*) begin
        eng_wa = 12'd0;
        eng_wd = 32'd0;
        eng_be = 4'd0;
        if (eng_we) begin
            case (st)
                S_C1: begin
                    eng_wa = out_a1[13:2];
                    eng_wd = {4{val_c1[7:0]}};
                    eng_be = 4'b0001 << out_a1[1:0];
                end
                S_P1: begin
                    eng_wa = out_p1[13:2];
                    eng_wd = {4{res_p1[7:0]}};
                    eng_be = 4'b0001 << out_p1[1:0];
                end
                S_C2: begin
                    eng_wa = out_a2[13:2];
                    eng_wd = {4{val_c2[7:0]}};
                    eng_be = 4'b0001 << out_a2[1:0];
                end
                S_P2: begin
                    eng_wa = out_p2[13:2];
                    eng_wd = {4{res_p2[7:0]}};
                    eng_be = 4'b0001 << out_p2[1:0];
                end
                S_FC: begin
                    eng_wa = out_lg[13:2];
                    eng_wd = res_fc;
                    eng_be = 4'b1111;
                end
                default: ;
            endcase
        end
    end

    //------------------------------------------------------------------------
    // 寄存器读回（组合 mux）
    //------------------------------------------------------------------------
    wire [7:0] logit_idx = roff[7:2] - 6'd41;

    assign reg_rdata =
        (roff == 8'h84) ? {24'd0, errcode_q, 1'b0, err_q, done_q, running} :
        (roff == 8'h88) ? cycles_q :
        (roff == 8'h8C) ? {16'd0, in_cnt} :
        (roff == 8'h94) ? {16'd0, wt_cnt} :
        (roff == 8'h9C) ? {18'd0, dbg_ptr_q} :
        (roff == 8'hA0) ? (running ? 32'd0 : (dbg_selw ? w_rdata : a_rdata)) :
        ((roff >= 8'hA4) && (roff <= 8'hC8)) ? logit_q[logit_idx] :
        32'd0;

endmodule
