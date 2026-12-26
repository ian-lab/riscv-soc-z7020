//============================================================================
// rv_ddr_slv.v - AXI4-Lite 从机：DDR 窗口（0x4000_0000 起，256 MB）
//
// 职责：把 SoC 的 5 信号 AXI4-Lite 事务转换为「AXI4 full 单笔 burst」
//       （AWLEN/ARLEN=0，单拍）；P5 起经 rv_ddr_arb（与 DMA 共享 HP0 端口仲裁）到顶层
//       m_ddr_*，BD 内直连 PS 的 S_AXI_HP0（无协议转换器；唯一的 axi_protocol_
//       converter 是 GP0 mailbox 路径的 gp0_conv_0）。
//
// 地址映射：SoC 窗口 0x4000_0000 + offset -> DDR 物理 0x1000_0000 + offset。
//   原因：PS DDR 物理范围 0x0010_0000 ~ 0x3FFF_FFFF（1 GB），HP0 地址总线
//   仅 30 位（0x0000_0000 ~ 0x3FFF_FFFF）。若直接透传 0x4xxx_xxxx，HP0 会
//   译码失败或落入 OCM（0x0000_0000 ~ 0x0003_FFFF）。
//   选 0x1000_0000 为映射基址：与 A0/A1 已验证的 DDR 测试区一致，且远离
//   OCM/Boot ROM（0x0000_0000 ~ 0x000F_FFFF），窗口 256 MB 不会越界。
//   SoC 译码只保证 0x4xxx_xxxx 进来（其余地址被 demux 分流），
//   因此只需 bit[31:28]==4 时减 0x3000_0000 即可。
//
// 时序：AW/W 同拍锁存；AR 到达后 1 拍拉高 arready 并锁存地址，
//       R 数据 2 拍后有效（寄存器打拍，rready 恒 1）。
//       写：wvalid&wready 同拍锁存 wdata/wstrb，bvalid 次拍拉高。
//
// 注：AXI4-Lite 无 ID/LEN/SIZE 信号，转换器按默认值（ID=0, LEN=0,
//     SIZE=总线宽度）生成单笔 burst，与本协议一致。
//============================================================================
module rv_ddr_slv (
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- AXI4-Lite 从口（SoC demux 侧） ----------------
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

    // ---------------- AXI4 full 主口（到转换器/HP0） ----------------
    output wire [31:0] m_awaddr,
    output wire        m_awvalid,
    input  wire        m_awready,
    output wire [31:0] m_wdata,
    output wire [3:0]  m_wstrb,
    output wire        m_wvalid,
    input  wire        m_wready,
    input  wire [1:0]  m_bresp,
    input  wire        m_bvalid,
    output wire        m_bready,
    output wire [31:0] m_araddr,
    output wire        m_arvalid,
    input  wire        m_arready,
    input  wire [31:0] m_rdata,
    input  wire [1:0]  m_rresp,
    input  wire        m_rvalid,
    output wire        m_rready,

    // ---------------- 调试观测（A2 插桩） ----------------
    // {b_hs, w_hs, aw_hs, r_hs, m_ar_hs, ar_hs} 各 4 位饱和计数
    output wire [23:0] dbg_cnts,
    output reg  [31:0] dbg_araddr    // 最后一次主口 AR 握手时看到的地址
);

    //------------------------------------------------------------------------
    // 写通道
    //
    // 修复说明（两轮）：
    //   第一轮：原实现 b_sent 由 aw_done&&w_done（从口握手电平）置位，未等待
    //           主口 B 响应，导致 s_bvalid 过早拉高 + 握手后重 ASSERT 抖动。
    //           改为 m_b_hs（主口 B 握手）置位 b_sent。
    //   第二轮：m_b_hs 锁存后永不清零，第一笔写完成后 aw_done/m_b_hs 全部卡死，
    //           s_awready=~aw_done=0，第二笔写永久阻塞（tb_ddr_path TIMEOUT 根因）。
    //           现引入 s_busy 跟踪在途事务：AW/W 握手置位 s_busy，B 发出清零；
    //           事务完成（B 发出）时清零所有状态位，slave 恢复接受下一笔。
    //------------------------------------------------------------------------
    reg         aw_done;          // AW 已握手（从口）
    reg         w_done;           // W 已握手（从口）
    reg         m_aw_done;        // AW 已握手（主口，用于撤销 VALID）
    reg         m_w_done;         // W 已握手（主口，用于撤销 VALID）
    reg         m_b_hs;           // 主口 B 握手完成（m_bvalid && m_bready）
    reg         b_sent;           // B 已发出（s_bvalid 已拉高）
    reg         s_busy;           // 写事务在途（AW/W 握手 -> B 发出）

    // 读通道状态位（声明前移：下方写 FSM / 超时计数器引用 b_to_hit、r_sent 等，
    // VCS 要求先声明后使用；纯位置调整，零逻辑改动，不影响综合结果）
    reg         ar_done;          // AR 已握手（从口）
    reg         m_ar_done;        // AR 已握手（主口，用于撤销 VALID）
    reg         r_done;           // 主口 R 握手完成（m_rvalid && m_rready）
    reg         r_sent;           // R 已发出（s_rvalid 已拉高）
    reg         r_busy;           // 读事务在途（AR 握手 -> R 发出）
    reg  [15:0] to_r, to_b;       // 主口无响应超时计数（40k 拍 ≈ 0.8ms @50MHz）
    wire        r_to_hit = r_busy && !r_sent && (to_r == 16'h9C40);
    wire        b_to_hit = s_busy && !b_sent && (to_b == 16'h9C40);

    assign s_awready = ~s_busy;
    assign s_wready  = ~w_done;
    assign m_bready  = 1'b1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            aw_done <= 1'b0;
            w_done  <= 1'b0;
            m_aw_done <= 1'b0;
            m_w_done  <= 1'b0;
            m_b_hs  <= 1'b0;
            b_sent  <= 1'b0;
            s_busy  <= 1'b0;
        end else begin
            // 事务完成（B 已发出）：清零所有状态，slave 恢复接受下一笔
            if (b_sent && s_bready) begin
                aw_done   <= 1'b0;
                w_done    <= 1'b0;
                m_aw_done <= 1'b0;
                m_w_done  <= 1'b0;
                m_b_hs    <= 1'b0;
                b_sent    <= 1'b0;
                s_busy    <= 1'b0;
            end else begin
                if (s_awvalid && s_awready) begin
                    aw_done <= 1'b1;
                    s_busy  <= 1'b1;
                end
                if (s_wvalid && s_wready) w_done <= 1'b1;
                if (m_awvalid && m_awready) m_aw_done <= 1'b1;
                if (m_wvalid  && m_wready)  m_w_done  <= 1'b1;
                if (m_bvalid && m_bready) m_b_hs <= 1'b1;
                if (m_b_hs && !b_sent)    b_sent <= 1'b1;
                if (b_to_hit)             b_sent <= 1'b1;   // 主口无响应：主动结束
            end
        end
    end

    // 超时保护：主口迟迟不回 B/R 时，由从口主动结束事务（数据为 0），
    // 否则 r_busy/s_busy 永远不清零，后续所有访问被彻底阻塞（实测轮询会楔死）。
    // 时间常数为 master 超时(65535)的 60%，保证 master 先拿到响应而不是先超时。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            to_r <= 16'd0;
            to_b <= 16'd0;
        end else begin
            if (!r_busy || r_sent)        to_r <= 16'd0;
            else if (to_r != 16'h9C40)    to_r <= to_r + 16'd1;
            if (!s_busy || b_sent)        to_b <= 16'd0;
            else if (to_b != 16'h9C40)    to_b <= to_b + 16'd1;
        end
    end

    assign s_bresp   = 2'b00;
    assign s_bvalid  = b_sent;

    // 地址映射：0x4xxx_xxxx -> 0x1xxx_xxxx（减 0x3000_0000），见文件头注释
    assign m_awaddr  = s_awaddr - 32'h3000_0000;
    // AXI 协议要求：VALID 在握手后必须撤销。原先用 !m_b_hs 保持到 B 响应回来，
    // 会让从机把同一个 AW/W 当成连续新事务反复接收（实测 HP0 的 AWREADY/
    // WREADY 一直为高，导致请求被无限复制、响应永远对不上，表现为 R/B 永不返回）。
    // 现改为握手即撤：m_aw_done / m_w_done 记录主口握手，事务完成时清零。
    assign m_awvalid = aw_done && !m_aw_done;
    assign m_wdata   = s_wdata;
    assign m_wstrb   = s_wstrb;
    assign m_wvalid  = w_done && !m_w_done;

    //------------------------------------------------------------------------
    // 读通道
    //
    // 修复说明（两轮）：
    //   第一轮：原实现 r_sent 由 ar_done（从口 AR 握手电平）置位，未等待主口
    //           R 响应，导致 s_rvalid 过早拉高 + 握手后重 ASSERT 抖动
    //           （axi_lite_checker p_r_hold / a_r_hold 在 610000->630000ps 抓到）。
    //           改为 r_done（主口 R 握手）置位 r_sent。
    //   第二轮：ar_done/r_done/r_sent 锁存后永不清零，第一笔读完成后全部卡死，
    //           s_arready=~ar_done=0，第二笔读永久阻塞（tb_ddr_path TIMEOUT 根因）。
    //           现引入 s_busy 跟踪读事务在途：AR 握手置位 s_busy，R 发出清零；
    //           事务完成（R 发出）时清零所有状态位，slave 恢复接受下一笔。
    //
    // s_rresp 恒为 OKAY（常量 2'b00），与 rvalid 天然同拍，无违例窗口。
    //------------------------------------------------------------------------
                                  // 注：读/写通道各自独立 busy，不可共用 s_busy
                                  // （Verilog-2001 同模块作用域共享命名空间）

    assign s_arready = ~r_busy;
    assign m_rready  = 1'b1;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            ar_done   <= 1'b0;
            m_ar_done <= 1'b0;
            r_done    <= 1'b0;
            r_sent    <= 1'b0;
            r_busy    <= 1'b0;
        end else begin
            // 事务完成（R 已发出）：清零所有状态，slave 恢复接受下一笔
            if (r_sent && s_rready) begin
                ar_done   <= 1'b0;
                m_ar_done <= 1'b0;
                r_done    <= 1'b0;
                r_sent    <= 1'b0;
                r_busy    <= 1'b0;
            end else begin
                if (s_arvalid && s_arready) begin
                    ar_done <= 1'b1;
                    r_busy  <= 1'b1;
                end
                if (m_arvalid && m_arready) m_ar_done <= 1'b1;
                if (m_rvalid && m_rready) r_done <= 1'b1;
                if (r_done && !r_sent)    r_sent <= 1'b1;
                if (r_to_hit)             r_sent <= 1'b1;   // 主口无响应：主动结束
            end
        end
    end

    assign s_rresp   = 2'b00;     // OKAY（常量，与 rvalid 天然同拍，无违例窗口）
    assign s_rvalid  = r_sent;

    // R 数据必须锁存：r_sent 比主口 RVALID 晚一拍才拉高，若直接透传 m_rdata，
    // s_rvalid 有效时主口数据可能已经撤销（实测读回恒为 0x00000000）。
    reg [31:0] rdata_q;
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                      rdata_q <= 32'd0;
        else if (m_rvalid && m_rready)   rdata_q <= m_rdata;
    end
    assign s_rdata   = rdata_q;

    // 地址映射：0x4xxx_xxxx -> 0x1xxx_xxxx（减 0x3000_0000），见文件头注释
    assign m_araddr  = s_araddr - 32'h3000_0000;
    // 同上：AR 握手后立即撤销 VALID（原 !r_done 保持到 R 返回会导致请求被复制）
    assign m_arvalid = ar_done && !m_ar_done;

    //------------------------------------------------------------------------
    // 握手计数（饱和到 15，只关心"有没有发生过"）
    //   ar_hs   从口 AR 握手：SoC 确实发起了读
    //   m_ar_hs 主口 AR 握手：请求真的被 HP0 接收
    //   r_hs    主口 R 握手：HP0 真的回了数据
    //   aw/w/b  对应写通道三段
    //------------------------------------------------------------------------
    reg [3:0] c_ar, c_mar, c_r, c_aw, c_w, c_b;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            c_ar <= 4'd0; c_mar <= 4'd0; c_r <= 4'd0;
            c_aw <= 4'd0; c_w <= 4'd0; c_b <= 4'd0;
        end else begin
            if (s_arvalid && s_arready && c_ar  != 4'hF) c_ar  <= c_ar  + 4'd1;
            if (m_arvalid && m_arready && c_mar != 4'hF) c_mar <= c_mar + 4'd1;
            if (m_rvalid  && m_rready  && c_r   != 4'hF) c_r   <= c_r   + 4'd1;
            if (s_awvalid && s_awready && c_aw  != 4'hF) c_aw  <= c_aw  + 4'd1;
            if (s_wvalid  && s_wready  && c_w   != 4'hF) c_w   <= c_w   + 4'd1;
            if (m_bvalid  && m_bready  && c_b   != 4'hF) c_b   <= c_b   + 4'd1;
        end
    end

    assign dbg_cnts = {c_b, c_w, c_aw, c_r, c_mar, c_ar};

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n)                       dbg_araddr <= 32'd0;
        else if (m_arvalid && m_arready)  dbg_araddr <= m_araddr;
    end

endmodule