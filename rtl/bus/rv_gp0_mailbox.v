//============================================================================
// rv_gp0_mailbox.v - GP0 mailbox：PS<->PL 受控握手寄存器组
//
// 背景：旧 PS<->PL 握手依赖 DDR 魔数（0x600DCAFE @ 物理 0x100000F0），把启动
// 门控与 DDR/HP0 健康度耦合在一起。本模块提供独立低速控制面：
//   PS  侧：M_AXI_GP0（AXI3、32-bit、基址 0x4000_0000）
//           -> axi_protocol_converter（SI=AXI3 / MI=AXI4LITE）
//           -> 本模块 g_* 从口；PS 软件访问 0x4000_00xx
//   核  侧：demux index 6，窗口 0xF010_0000 + 偏移；固件经 soc.h 助手访问
// 两侧为相互独立的 AXI4-Lite 从机 FSM，共享同一组 8 寄存器。每个寄存器按
// 协议约定恰有一个写方、读方可在任一侧 => 硬件无需仲裁器。
//
// 寄存器映射（页内偏移，两侧视图一致）：
//   0x00 PS_SEQ_W     GP0 写 / 双方读   消息序号：PS 每发布一条消息 +1，PL 监视变化
//   0x04 PS_CMD       GP0 写 / 双方读   命令码（命令集见固件文档）
//   0x08 PS_PAYLOAD   GP0 写 / 双方读   32-bit 参数
//   0x0C PL_STATUS    核写 / GP0 读     bit0=busy，其余=错误码
//   0x10 PL_SEQ_R     核写 / GP0 读     响应序号：核每完成一个响应 +1
//   0x14 PL_PAYLOAD   核写 / GP0 读     响应值
//   0x18 MB_ID        常量 / 双方读     0x4D423100（"MB1"）——读回即证明通路真实
//   0x1C PL_HEARTBEAT 硬件计数 / 双方读 自由运行 @ clk，不依赖固件的活性证据
//
// 访问规则：
//   读：偏移 < 0x20 -> OKAY；否则 SLVERR(2'b11)（两侧相同）。
//   写：属主侧写属主寄存器 -> OKAY；跨侧写或越界 -> SLVERR(2'b11)（让编程错误显形，
//       不做静默吞写）。
//
// 译码说明：仅使用地址低 8 位做页内偏移。核侧上层地址由 demux 严格限定
// （a[31:16]==0xF010）；GP0 侧为转换器直连单目的地，上位地址透传不参与译码。
//
// 时序约定沿用 rv_axi_lite_misc_slv 的已验证模式：
//   * bresp/rresp 与 bvalid/rvalid 同拍翻转（避免 demux 选通晚一拍违例）
//   * 每侧单 FSM 串行化本侧 AW/W/B 与 AR/R；两侧 FSM 独立、可并发
//   * 写执行脉冲 wr_fire = (S_WR && wvalid)，属主写使能由上层组合给出
//============================================================================

//--------------------------------------------------------------------------
// 单侧 AXI4-Lite 从口握手时序（不含寄存器访问语义，由上层填充合法性）
//--------------------------------------------------------------------------
module rv_mb_port (
    input  wire        clk,
    input  wire        rst_n,
    input  wire [31:0] awaddr,
    input  wire        awvalid,
    output wire        awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wvalid,
    output wire        wready,
    output wire        bvalid,
    input  wire        bready,
    input  wire [31:0] araddr,
    input  wire        arvalid,
    output wire        arready,
    output wire        rvalid,
    input  wire        rready,
    // 捕获地址（寄存输出，供上层译码）
    output wire [31:0] aw_addr_q,
    output wire [31:0] ar_addr_q,
    // 写执行脉冲（单拍，与 W 握手同拍）
    output wire        wr_fire,
    // 合法性输入（上层由 *_addr_q 组合得出；与 valid 同拍稳定）
    input  wire        wr_legal,
    input  wire        rd_legal,
    output wire [1:0]  bresp,
    output wire [1:0]  rresp
);

    localparam [1:0] S_IDLE = 2'd0, S_WR = 2'd1, S_WB = 2'd2, S_RR = 2'd3;

    reg [1:0]  st;
    reg [31:0] aw_q, ar_q;

    assign awready   = (st == S_IDLE);
    assign arready   = (st == S_IDLE);
    assign wready    = (st == S_WR);
    assign bvalid    = (st == S_WB);
    assign rvalid    = (st == S_RR);
    assign wr_fire   = (st == S_WR) && wvalid;
    assign aw_addr_q = aw_q;
    assign ar_addr_q = ar_q;

    // 响应与 valid 同拍（misc_slv 教训：纯组合晚一拍会触发 p_hold 违例）
    assign bresp = (st == S_WB) ? (wr_legal ? 2'b00 : 2'b11) : 2'b00;
    assign rresp = (st == S_RR) ? (rd_legal ? 2'b00 : 2'b11) : 2'b00;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            st   <= S_IDLE;
            aw_q <= 32'd0;
            ar_q <= 32'd0;
        end else begin
            case (st)
                S_IDLE: begin
                    if (awvalid) begin
                        aw_q <= awaddr;
                        st   <= S_WR;
                    end else if (arvalid) begin
                        ar_q <= araddr;
                        st   <= S_RR;
                    end
                end
                S_WR: if (wvalid) st <= S_WB;
                S_WB: if (bready) st <= S_IDLE;
                S_RR: if (rready) st <= S_IDLE;
                default: st <= S_IDLE;
            endcase
        end
    end

endmodule

//--------------------------------------------------------------------------
// mailbox 顶层：双从口 + 共享寄存器组 + 心跳计数
//--------------------------------------------------------------------------
module rv_gp0_mailbox (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- 核侧（demux index 6，标准 AXI4-Lite 从机） ----------------
    input  wire [31:0] s_awaddr,
    input  wire        s_awvalid,
    output wire        s_awready,
    input  wire [31:0] s_wdata,
    input  wire [3:0]  s_wstrb,
    input  wire        s_wvalid,
    output wire        s_wready,
    output wire [1:0]  s_bresp,
    output wire        s_bvalid,
    input  wire        s_bready,
    input  wire [31:0] s_araddr,
    input  wire        s_arvalid,
    output wire        s_arready,
    output wire [31:0] s_rdata,
    output wire [1:0]  s_rresp,
    output wire        s_rvalid,
    input  wire        s_rready,

    // ---------------- GP0 侧（axi_protocol_converter MI=AXI4LITE，从机） --------
    input  wire [31:0] g_awaddr,
    input  wire        g_awvalid,
    output wire        g_awready,
    input  wire [31:0] g_wdata,
    input  wire [3:0]  g_wstrb,
    input  wire        g_wvalid,
    output wire        g_wready,
    output wire [1:0]  g_bresp,
    output wire        g_bvalid,
    input  wire        g_bready,
    input  wire [31:0] g_araddr,
    input  wire        g_arvalid,
    output wire        g_arready,
    output wire [31:0] g_rdata,
    output wire [1:0]  g_rresp,
    output wire        g_rvalid,
    input  wire        g_rready,
    
    // ---------------- P9: PS 侧消息发布事件 ----------------
    output wire        evt_pulse
);

    localparam [7:0]     O_PS_SEQ_W   = 8'h00;
    localparam [7:0]     O_PS_CMD     = 8'h04;
    localparam [7:0]     O_PS_PAYLOAD = 8'h08;
    localparam [7:0]     O_PL_STATUS  = 8'h0C;
    localparam [7:0]     O_PL_SEQ_R   = 8'h10;
    localparam [7:0]     O_PL_PAYLOAD = 8'h14;
    localparam [7:0]     O_MB_ID      = 8'h18;
    localparam [7:0]     O_HEARTBEAT  = 8'h1C;
    localparam [31:0]    MB_ID_VALUE  = 32'h4D42_3100;

    //------------------------------------------------------------------
    // 寄存器组（每寄存器唯一写方；心跳由硬件驱动）
    // 注意：必须先于 rd_mux 等函数声明——VCS 不允许函数前向引用后文信号
    //------------------------------------------------------------------
    reg [31:0] ps_seq_w, ps_cmd, ps_payload;
    reg [31:0] pl_status, pl_seq_r, pl_payload;
    reg [31:0] heartbeat;

    //------------------------------------------------------------------
    // 按字节合并写
    //------------------------------------------------------------------
    function [31:0] merge_bytes(input [31:0] oldv, input [31:0] newv,
                                input [3:0] strb);
        integer b;
        reg [31:0] r;
        begin
            r = oldv;
            for (b = 0; b < 4; b = b + 1)
                if (strb[b]) r[b*8 +: 8] = newv[b*8 +: 8];
            merge_bytes = r;
        end
    endfunction


    //------------------------------------------------------------------
    // 两侧端口 FSM 实例
    //------------------------------------------------------------------
    wire [31:0] c_aw_q, c_ar_q, g_aw_q, g_ar_q;
    wire        c_wr_fire, g_wr_fire;

    // 写合法性：核侧属主 0x0C/0x10/0x14；GP0 侧属主 0x00/0x04/0x08
    wire c_wr_ok = (c_aw_q[7:0] == O_PL_STATUS)
                || (c_aw_q[7:0] == O_PL_SEQ_R)
                || (c_aw_q[7:0] == O_PL_PAYLOAD);
    wire g_wr_ok = (g_aw_q[7:0] == O_PS_SEQ_W)
                || (g_aw_q[7:0] == O_PS_CMD)
                || (g_aw_q[7:0] == O_PS_PAYLOAD);
    // 读合法性：页内偏移均可读
    wire c_rd_ok = (c_ar_q[7:0] < 8'h20);
    wire g_rd_ok = (g_ar_q[7:0] < 8'h20);

    rv_mb_port u_port_core (
        .clk       (clk),
        .rst_n     (rst_n),
        .awaddr    (s_awaddr),
        .awvalid   (s_awvalid),
        .awready   (s_awready),
        .wdata     (s_wdata),
        .wstrb     (s_wstrb),
        .wvalid    (s_wvalid),
        .wready    (s_wready),
        .bvalid    (s_bvalid),
        .bready    (s_bready),
        .araddr    (s_araddr),
        .arvalid   (s_arvalid),
        .arready   (s_arready),
        .rvalid    (s_rvalid),
        .rready    (s_rready),
        .aw_addr_q (c_aw_q),
        .ar_addr_q (c_ar_q),
        .wr_fire   (c_wr_fire),
        .wr_legal  (c_wr_ok),
        .rd_legal  (c_rd_ok),
        .bresp     (s_bresp),
        .rresp     (s_rresp)
    );

    rv_mb_port u_port_gp0 (
        .clk       (clk),
        .rst_n     (rst_n),
        .awaddr    (g_awaddr),
        .awvalid   (g_awvalid),
        .awready   (g_awready),
        .wdata     (g_wdata),
        .wstrb     (g_wstrb),
        .wvalid    (g_wvalid),
        .wready    (g_wready),
        .bvalid    (g_bvalid),
        .bready    (g_bready),
        .araddr    (g_araddr),
        .arvalid   (g_arvalid),
        .arready   (g_arready),
        .rvalid    (g_rvalid),
        .rready    (g_rready),
        .aw_addr_q (g_aw_q),
        .ar_addr_q (g_ar_q),
        .wr_fire   (g_wr_fire),
        .wr_legal  (g_wr_ok),
        .rd_legal  (g_rd_ok),
        .bresp     (g_bresp),
        .rresp     (g_rresp)
    );

    //------------------------------------------------------------------
    // 寄存器写逻辑 + 心跳
    //------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ps_seq_w   <= 32'd0;
            ps_cmd     <= 32'd0;
            ps_payload <= 32'd0;
            pl_status  <= 32'd0;
            pl_seq_r   <= 32'd0;
            pl_payload <= 32'd0;
            heartbeat  <= 32'd0;
        end else begin
            heartbeat <= heartbeat + 32'd1;
            if (c_wr_fire && c_wr_ok) begin
                case (c_aw_q[7:0])
                    O_PL_STATUS:  pl_status  <= merge_bytes(pl_status,  s_wdata, s_wstrb);
                    O_PL_SEQ_R:   pl_seq_r   <= merge_bytes(pl_seq_r,   s_wdata, s_wstrb);
                    O_PL_PAYLOAD: pl_payload <= merge_bytes(pl_payload, s_wdata, s_wstrb);
                    default: ;
                endcase
            end
            if (g_wr_fire && g_wr_ok) begin
                case (g_aw_q[7:0])
                    O_PS_SEQ_W:   ps_seq_w   <= merge_bytes(ps_seq_w,   g_wdata, g_wstrb);
                    O_PS_CMD:     ps_cmd     <= merge_bytes(ps_cmd,     g_wdata, g_wstrb);
                    O_PS_PAYLOAD: ps_payload <= merge_bytes(ps_payload, g_wdata, g_wstrb);
                    default: ;
                endcase
            end
        end
    end

    //------------------------------------------------------------------
    // 读数据输出（各自寄存地址的组合多路选择）
    // 修正（C1a）：弃用「function + 连续 assign」形式——VCS 等仿真器对该
    // 形式只跟踪形参敏感性，函数体内寄存器变化而形参不变时不重求值
    // （陈旧读）。综合/硬件语义不受影响（真组合逻辑），仿真必须全敏感。
    // TB 连续同偏移读（T6/T7 轮询）曾因此产生 8 个假失败。
    //------------------------------------------------------------------
    reg [31:0] c_rdata_mux, g_rdata_mux;

    always @(*) begin
        case (c_ar_q[7:0])
            O_PS_SEQ_W:   c_rdata_mux = ps_seq_w;
            O_PS_CMD:     c_rdata_mux = ps_cmd;
            O_PS_PAYLOAD: c_rdata_mux = ps_payload;
            O_PL_STATUS:  c_rdata_mux = pl_status;
            O_PL_SEQ_R:   c_rdata_mux = pl_seq_r;
            O_PL_PAYLOAD: c_rdata_mux = pl_payload;
            O_MB_ID:      c_rdata_mux = MB_ID_VALUE;
            O_HEARTBEAT:  c_rdata_mux = heartbeat;
            default:      c_rdata_mux = 32'd0;
        endcase
    end

    always @(*) begin
        case (g_ar_q[7:0])
            O_PS_SEQ_W:   g_rdata_mux = ps_seq_w;
            O_PS_CMD:     g_rdata_mux = ps_cmd;
            O_PS_PAYLOAD: g_rdata_mux = ps_payload;
            O_PL_STATUS:  g_rdata_mux = pl_status;
            O_PL_SEQ_R:   g_rdata_mux = pl_seq_r;
            O_PL_PAYLOAD: g_rdata_mux = pl_payload;
            O_MB_ID:      g_rdata_mux = MB_ID_VALUE;
            O_HEARTBEAT:  g_rdata_mux = heartbeat;
            default:      g_rdata_mux = 32'd0;
        endcase
    end

    assign s_rdata = c_rdata_mux;
    assign g_rdata = g_rdata_mux;

    //------------------------------------------------------------------
    // P9: PS 侧消息发布事件脉冲——GP0 属主写 PS_SEQ_W 拍（协议 v1
    //   READY 广播 riding 在此事件上）。仅 SEQ_W 触发：CMD/PAYLOAD
    //   先行写不单独成事件，SEQ_W 是消息提交的最后一步。
    //------------------------------------------------------------------
    assign evt_pulse = g_wr_fire && g_wr_ok && (g_aw_q[7:0] == O_PS_SEQ_W);

endmodule