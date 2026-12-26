//============================================================================
// rv_ddr_arb.v - P5 DDR 通路双主仲裁器（rv_ddr_slv 与 rv_dma 共享 m_ddr_* 单拍口）
//
// 背景：BD 内 soc_0/m_ddr_* 直连 PS S_AXI_HP0，HP0 突发信号被常量绑死
//       （AWLEN/ARLEN=0、固定 ID，见 design_1.bd c0_4/c1_2/c2_3/c0_6 网络），
//       因此共享口结构上严格单笔事务。本仲裁器让两个 owner 以「每事务轮转」
//       共享该口：读通道无锁轮转 + 所有权 FIFO 路由响应；写通道用槽位锁
//       （AW/W 成对授权，B 按所有权 FIFO 路由）。所有事务同 ID ⇒ 响应必按序，
//       FIFO 路由成立。
//
// owner 约定（AXI 子集合规）：
//   * valid 一旦拉高必须保持到 ready 握手（addr/data 同步稳定）
//   * owner 侧 ready 只在「共享口真实握手发生的那一拍」给出——owner 的
//     握手当拍撤销纪律（rv_ddr_slv / rv_axi_lite_master 同款）据此自保，
//     绝不能在共享口握手前撤 valid
//   * bready/rready 由 owner 驱动（现有两 owner 均恒 1）；owner 未消费时
//     共享口对应通道被反压（sh_*ready 跟随队首 owner 的 ready）
//   * owner A（ddr_slv）自身严格串行（≤1R+1W 在途）；owner D（dma）自行
//     按 RD_CAP/WR_CAP 门控 outstanding，仲裁器信任其不超发（FIFO 深度留裕量）
//
// 已知代价：写槽位释放为寄存式，背靠背写之间有一拍气泡——相对 HP0 十几拍
// 的往返延迟可忽略，v1 接受。DMA 非活动时本模块为纯 mux 直通，不向 DDR
// 路径插入任何额外逻辑拍数。
//============================================================================
module rv_ddr_arb #(
    parameter FIFO_DEPTH = 8            // 读/写所有权 FIFO 各自深度（须 ≥ 两 owner cap 之和）
)(
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- owner A（rv_ddr_slv / CPU 侧） ----------------
    input  wire [31:0] a_awaddr,
    input  wire        a_awvalid,
    output wire        a_awready,
    input  wire [31:0] a_wdata,
    input  wire [3:0]  a_wstrb,
    input  wire        a_wvalid,
    output wire        a_wready,
    output wire [1:0]  a_bresp,
    output wire        a_bvalid,
    input  wire        a_bready,
    input  wire [31:0] a_araddr,
    input  wire        a_arvalid,
    output wire        a_arready,
    output wire [31:0] a_rdata,
    output wire [1:0]  a_rresp,
    output wire        a_rvalid,
    input  wire        a_rready,

    // ---------------- owner D（rv_dma） ----------------
    input  wire [31:0] d_awaddr,
    input  wire        d_awvalid,
    output wire        d_awready,
    input  wire [31:0] d_wdata,
    input  wire [3:0]  d_wstrb,
    input  wire        d_wvalid,
    output wire        d_wready,
    output wire [1:0]  d_bresp,
    output wire        d_bvalid,
    input  wire        d_bready,
    input  wire [31:0] d_araddr,
    input  wire        d_arvalid,
    output wire        d_arready,
    output wire [31:0] d_rdata,
    output wire [1:0]  d_rresp,
    output wire        d_rvalid,
    input  wire        d_rready,

    // ---------------- 共享口（顶层 m_ddr_* -> S_AXI_HP0） ----------------
    output wire [31:0] sh_awaddr,
    output wire        sh_awvalid,
    input  wire        sh_awready,
    output wire [31:0] sh_wdata,
    output wire [3:0]  sh_wstrb,
    output wire        sh_wvalid,
    input  wire        sh_wready,
    input  wire [1:0]  sh_bresp,
    input  wire        sh_bvalid,
    output wire        sh_bready,
    output wire        sh_arvalid,
    output wire [31:0] sh_araddr,
    input  wire        sh_arready,
    input  wire [31:0] sh_rdata,
    input  wire [1:0]  sh_rresp,
    input  wire        sh_rvalid,
    output wire        sh_rready
);

    localparam integer PW = $clog2(FIFO_DEPTH);      // FIFO_DEPTH=8 -> PW=3
    localparam integer CW = PW + 1;                  // 计数 0..DEPTH 需 DEPTH+1... 即 CW 位
    localparam [CW-1:0] DEPTH_C  = FIFO_DEPTH;
    localparam [PW-1:0] PTR_LAST = FIFO_DEPTH - 1;

    //========================================================================
    // 读通道：无锁轮转 + 所有权 FIFO
    //========================================================================
    reg rr_rd;                                   // 1 => 双请求时 A 优先
    wire gnt_a_rd = a_arvalid && (!d_arvalid ||  rr_rd);
    wire gnt_d_rd = d_arvalid && (!a_arvalid || !rr_rd);

    assign sh_arvalid = gnt_a_rd ? a_arvalid : (gnt_d_rd ? d_arvalid : 1'b0);
    assign sh_araddr  = gnt_a_rd ? a_araddr  : d_araddr;

    wire rd_hs = sh_arvalid && sh_arready;       // 共享口 AR 真实握手

    // 所有权 FIFO（组合头读；深度小，寄存器阵列即可）
    reg [0:0]     rd_own [0:FIFO_DEPTH-1];
    reg [CW-1:0]  rd_cnt;
    reg [PW-1:0]  rd_wp,  rd_rp;

    wire rd_push = rd_hs;
    wire rd_pop  = sh_rvalid && sh_rready;
    wire rd_head_is_a = (rd_cnt != 0) && (rd_own[rd_rp] == 1'b0);
    // P5 fix (fifo_cnt_overwrite): 同拍资格判定（含满/空排除），供计数互斥更新。
    wire rd_do_push = rd_push && (rd_cnt != DEPTH_C);
    wire rd_do_pop  = rd_pop  && (rd_cnt != 0);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            rd_cnt <= {CW{1'b0}};
            rd_wp  <= {PW{1'b0}};
            rd_rp  <= {PW{1'b0}};
            rr_rd  <= 1'b0;
        end else begin
            if (rd_hs) rr_rd <= ~rr_rd;          // 读轮转指针：握手后易位
            // P5 fix (fifo_cnt_overwrite): 此前 push/pop 同拍时对 rd_cnt 的两条 NBA
            // 相互覆盖（后写胜出），净计数丢 1——所有权 FIFO 漂移，后续 R 拍到达时
            // rc=0 被 srr 恒高静默吞掉，传输完成数永久少 1 而 deadlock（实测每笔
            // 传输恰丢一拍）。改为资格信号互斥分支；指针照常独立推进。
            if (rd_do_push) begin
                rd_own[rd_wp] <= gnt_d_rd;
                rd_wp <= (rd_wp == PTR_LAST) ? {PW{1'b0}} : rd_wp + 1'b1;
            end
            if (rd_do_pop) begin
                rd_rp <= (rd_rp == PTR_LAST) ? {PW{1'b0}} : rd_rp + 1'b1;
            end
            case ({rd_do_push, rd_do_pop})
                2'b10:   rd_cnt <= rd_cnt + 1'b1;
                2'b01:   rd_cnt <= rd_cnt - 1'b1;
                default: ;                        // 同拍既推又弹：计数相消不动
            endcase
        end
    end

    // 响应路由：按队首所有权分发；owner 未消费则反压共享口
    assign a_rvalid  = sh_rvalid &&  rd_head_is_a;
    assign d_rvalid  = sh_rvalid && (rd_cnt != 0) && !rd_head_is_a;
    assign a_rdata   = sh_rdata;
    assign d_rdata   = sh_rdata;
    assign a_rresp   = sh_rresp;
    assign d_rresp   = sh_rresp;
    // owner 侧 ready：仅在共享口真实握手拍给出（见文件头约定）
    assign a_arready = gnt_a_rd && rd_hs;
    assign d_arready = gnt_d_rd && rd_hs;

    assign sh_rready = (rd_cnt == 0) ? 1'b1 :
                       (rd_head_is_a ? a_rready : d_rready);

    //========================================================================
    // 写通道：槽位锁（AW/W 成对授权）+ 所有权 FIFO（B 路由）
    //   槽位占用期间强制 mux 到持有者，另一 owner 的 valid 保持等待（AXI 合规）。
    //   释放条件：持有者的 AW 与 W 均已握手（寄存式，含一拍释放延迟）。
    //   B 在槽位内 AW 握手时压入 FIFO，B 握手弹出。
    //========================================================================
    reg  slot_v, slot_own;                       // slot_own: 0=A 持有, 1=D 持有
    reg  cur_aw_hs, cur_w_hs;                    // 当前槽位持有者的阶段完成标志
    reg  rr_wr;                                  // 1 => 双请求时 A 优先

    wire a_blk = slot_v &&  slot_own;            // D 持有 -> A 被屏蔽
    wire d_blk = slot_v && !slot_own;            // A 持有 -> D 被屏蔽

    wire a_wr_wants = (a_awvalid | a_wvalid) && !a_blk;
    wire d_wr_wants = (d_awvalid | d_wvalid) && !d_blk;

    wire sel_a = a_wr_wants && (!d_wr_wants ||  rr_wr);
    wire sel_d = d_wr_wants && (!a_wr_wants || !rr_wr);

    // 槽位内强制持有者；空闲时按轮转选择
    wire wr_use_a = slot_v ? !slot_own : sel_a;
    wire wr_use_d = slot_v ?  slot_own : sel_d;

    assign sh_awvalid = wr_use_a ? a_awvalid : (wr_use_d ? d_awvalid : 1'b0);
    assign sh_awaddr  = wr_use_a ? a_awaddr  : d_awaddr;
    assign sh_wvalid  = wr_use_a ? a_wvalid  : (wr_use_d ? d_wvalid  : 1'b0);
    assign sh_wdata   = wr_use_a ? a_wdata   : d_wdata;
    assign sh_wstrb   = wr_use_a ? a_wstrb   : d_wstrb;

    wire aw_hs = sh_awvalid && sh_awready;       // 共享口 AW 真实握手
    wire w_hs  = sh_wvalid  && sh_wready;        // 共享口 W  真实握手

    // owner 侧 ready：仅在共享口真实握手拍给出
    assign a_awready = wr_use_a && aw_hs;
    assign d_awready = wr_use_d && aw_hs;
    assign a_wready  = wr_use_a && w_hs;
    assign d_wready  = wr_use_d && w_hs;

    // 所有权 FIFO（写）：共享口 AW 握手压入，B 握手弹出
    reg [0:0]     wr_own [0:FIFO_DEPTH-1];
    reg [CW-1:0]  wr_cnt;
    reg [PW-1:0]  wr_wp,  wr_rp;

    // 共享口 AW 握手即一笔写事务成立（槽位机制保证单 owner 呈现、握手后撤销）。
    // 注意：槽位获取拍本身就可能完成 AW 握手（空闲拍组合选择已拉高 valid，
    // 共享口 ready 为 1），此刻 slot_v 尚为 0——不能用 slot_v 门控，否则漏压。
    // P5 fix (wr_owner_eff): 所有权位必须取当拍有效属主——槽位获取拍 slot_own 仍是
    // 旧值（寄存更新），直接用会把 DMA 的首笔写记成 A 所有，B 响应被误路由给空闲
    // CPU 代理（其 bready 恒 1）静默偷走，DMA 完成计数永久错位。
    wire wr_owner_eff = slot_v ? slot_own : sel_d;
    wire wr_push = aw_hs;
    wire wr_pop  = sh_bvalid && sh_bready;
    wire wr_head_is_a = (wr_cnt != 0) && (wr_own[wr_rp] == 1'b0);
    // P5 fix (fifo_cnt_overwrite): 同读通道——wr_cnt 同拍覆盖丢数同款校正。
    wire wr_do_push = wr_push && (wr_cnt != DEPTH_C);
    wire wr_do_pop  = wr_pop  && (wr_cnt != 0);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            slot_v    <= 1'b0;
            slot_own  <= 1'b0;
            cur_aw_hs <= 1'b0;
            cur_w_hs  <= 1'b0;
            rr_wr     <= 1'b0;
            wr_cnt    <= {CW{1'b0}};
            wr_wp     <= {PW{1'b0}};
            wr_rp     <= {PW{1'b0}};
        end else begin
            if (!slot_v) begin
                if (sel_a || sel_d) begin        // 获取：登记持有者；获取拍即完成的
                    slot_v    <= 1'b1;           // AW/W 握手必须当拍捕获，否则槽位卡死
                    slot_own  <= sel_d;
                    cur_aw_hs <= aw_hs;
                    cur_w_hs  <= w_hs;
                end
            end else begin
                if (aw_hs) cur_aw_hs <= 1'b1;
                if (w_hs)  cur_w_hs  <= 1'b1;
                if ((cur_aw_hs | aw_hs) && (cur_w_hs | w_hs)) begin
                    slot_v <= 1'b0;              // AW&W 均完成：释放槽位
                    rr_wr  <= ~rr_wr;            // 轮转指针易位
                end
            end

            if (wr_do_push) begin
                wr_own[wr_wp] <= wr_owner_eff;
                wr_wp <= (wr_wp == PTR_LAST) ? {PW{1'b0}} : wr_wp + 1'b1;
            end
            if (wr_do_pop) begin
                wr_rp <= (wr_rp == PTR_LAST) ? {PW{1'b0}} : wr_rp + 1'b1;
            end
            case ({wr_do_push, wr_do_pop})
                2'b10:   wr_cnt <= wr_cnt + 1'b1;
                2'b01:   wr_cnt <= wr_cnt - 1'b1;
                default: ;                        // 同拍既推又弹：计数相消不动
            endcase
        end
    end

    // B 响应路由
    assign a_bvalid  = sh_bvalid &&  wr_head_is_a;
    assign d_bvalid  = sh_bvalid && (wr_cnt != 0) && !wr_head_is_a;
    assign a_bresp   = sh_bresp;
    assign d_bresp   = sh_bresp;
    assign sh_bready = (wr_cnt == 0) ? 1'b1 :
                       (wr_head_is_a ? a_bready : d_bready);

    //--------------------------------------------------------------------------
    // 仿真防护（合成时剔除）：FIFO 溢出 / 空队首响应
    //--------------------------------------------------------------------------
    // synopsys translate_off
    always @(posedge clk) begin
        if (rst_n) begin
            if (rd_push && rd_cnt == DEPTH_C)
                $display("[ARB %t] ERROR: rd ownership fifo overflow", $time);
            if (wr_push && wr_cnt == DEPTH_C)
                $display("[ARB %t] ERROR: wr ownership fifo overflow", $time);
            if (sh_rvalid && rd_cnt == 0)
                $display("[ARB %t] ERROR: R response with empty rd fifo", $time);
            if (sh_bvalid && wr_cnt == 0)
                $display("[ARB %t] ERROR: B response with empty wr fifo", $time);
        end
    end
    // synopsys translate_on

endmodule