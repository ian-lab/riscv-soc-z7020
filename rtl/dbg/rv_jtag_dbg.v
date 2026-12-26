//============================================================================
// rv_jtag_dbg.v - 经 BSCANE2 的「JTAG 逻辑串口」
//
// 目的：板卡没有可用串口时，把 CPU 的 printf 输出通过现有 JTAG 线传出来，
//       不需要任何额外硬件。
//
// 早期版本用「capture 时弹栈」推进读指针，上板实测会成簇丢字符：
// FPGA 弹了 194 个字节，host 只收到 172 个。原因是 hw_server 偶发对同一轮
// 扫描重试，一次扫描里出现两次 capture，第一次取走的字节被第二次覆盖。
// 「谁消费了这个字节」这种跨时钟握手天生不可靠。
//
// 现改为**无握手**设计：缓冲区是一个可按地址读取的窗口。
//   * host 在 TDI 里带上要读的地址（低 9 位）
//   * FPGA 在 capture 时给出该地址上的字节 + valid 位
//   * 地址有 1 轮流水（本轮输出的是上一轮 TDI 里的地址），host 自己对齐即可
// 读写指针、弹栈、跨时钟握手全部消失，重试也就无害了。
//
// DR 布局（32 位，bit0 先出）：
//   [31]     valid      addr_q < wr_ptr，即该地址确实有数据
//   [30:20]  wr_ptr     已写入字节数（11 位），host 用它判断还有多少可读
//   [19:12]  data       该地址上的字节
//   [11:0]   保留 0
//
// 缓冲 1024 字节：CoreMark 的完整报告约 573 字节，512 会回卷覆盖开头。
// host 在 TDI 低 10 位送地址。
//
// 存储必须是分布式 RAM（异步读）：JTAG 域要按任意地址立即取数。
// 用 (* ram_style = "distributed" *) 明确约束，否则会被推断成同步读的 BRAM，
// 拿到的就是过期数据（这个坑在早期版本已经踩过一次）。
//============================================================================
module rv_jtag_dbg (
    input  wire       clk,
    input  wire       rst_n,

    input  wire       wr_en,          // 单拍写脉冲（clk 域）
    input  wire [7:0] wr_data,

    output wire [10:0] wr_ptr         // 已写入字节数（供状态观测）
);

    //------------------------------------------------------------------------
    // 缓冲区：1024 字节，clk 域写、JTAG 域异步读
    //------------------------------------------------------------------------
    (* ram_style = "distributed" *)
    reg  [7:0]  mem [0:1023];
    reg  [10:0] wptr;

    assign wr_ptr = wptr;

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wptr <= 11'd0;
        end else if (wr_en) begin
            mem[wptr[9:0]] <= wr_data;
            wptr <= wptr + 11'd1;
        end
    end

    //------------------------------------------------------------------------
    // JTAG 侧：BSCANE2（USER1）
    //------------------------------------------------------------------------
    wire capture, drck, bs_reset, shift, tck, tdi, update;
    wire sel, runtest;
    wire tdo;

    reg  [31:0] sr;
    reg  [9:0]  addr_q;               // 上一轮 TDI 送来的读地址

    // clk 域取样寄存器（读写都在 clk 域完成，避免跨时钟异步读存储器）
    reg  [9:0]  a_s1, a_s2;
    reg  [7:0]  rdata_q;
    reg         rvalid_q;

    BSCANE2 #(
        .JTAG_CHAIN (1)               // USER1
    ) u_bscan (
        .CAPTURE (capture),
        .DRCK    (drck),
        .RESET   (bs_reset),
        .RUNTEST (runtest),
        .SEL     (sel),
        .SHIFT   (shift),
        .TCK     (tck),
        .TDI     (tdi),
        .TDO     (tdo),
        .UPDATE  (update)
    );

    assign tdo = sr[0];

    always @(posedge drck or posedge bs_reset) begin
        if (bs_reset) begin
            sr <= 32'd0;
        end else if (capture) begin
            // 只取 clk 域已经寄存好的结果，不在 JTAG 时钟域直接读存储器
            // 拼接恰好 32 位：valid(1) + wptr(11) + data(8) + 保留(12)
            sr <= {rvalid_q, wptr, rdata_q, 12'd0};
        end else if (shift) begin
            sr <= {tdi, sr[31:1]};
        end
    end

    // 地址在 UPDATE 时锁存：本轮移入的地址留到下一轮 capture 使用。
    // UPDATE 在一轮扫描里出现两次（IR 和 DR），但两次锁的都是同一个值
    // （IR 更新时 sr 里还是上一轮的地址），因此是幂等的，不会错位。
    //
    // 注意：这里**不用** bs_reset 清地址。测试发现 Test-Logic-Reset 会偶发
    // 出现在两次扫描之间，一旦把地址清成 0，那一轮就会读到 mem[0]，表现为
    // 输出里成片出现 mem[0] 的那个字符。地址宁可保持旧值，由 host 显式覆盖。
    // 用系统复位（而非 bs_reset）给地址一个确定初值，避免上电后为 X
    //
    // 采样边沿用 negedge tck：BSCANE2 的 UPDATE 在 TCK 上升沿变化，
    // 若在 posedge tck 采样会有建立时间竞争。这是采样 TAP 状态输出的标准做法。
    //
    // 另外挡掉 sr[9:0]==0 的更新：host 送的地址恒为 addr+1，永远不为 0，
    // 所以收到 0 只可能是 hw_server 重试某轮扫描时把 TDI 填了零。若照单全收，
    // 那一轮就会去读 mem[0]，输出里会成片冒出 mem[0] 的那个字符（实测就是如此）。
    always @(negedge tck or negedge rst_n) begin
        if (!rst_n)
            addr_q <= 10'd0;
        else if (update && (sr[9:0] != 10'd0))
            addr_q <= sr[9:0];
    end

    //------------------------------------------------------------------------
    // 跨时钟域取样：JTAG 侧只给地址，读存储器在 clk 域完成（同步读）
    //
    // 直接在 JTAG 时钟域组合读 mem 会被推断成同步读的 BRAM，拿到过期数据
    // （实测表现为随机冒出错误的换行）。这里把读操作搬回 clk 域：
    //   地址 addr_q --2FF--> a_s2 --同步读--> rdata_q / rvalid_q
    // 两次扫描间隔约 1 ms（>6 万个 clk），寄存器早已稳定，顺序完全来得及。
    //------------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            a_s1     <= 10'd0;
            a_s2     <= 10'd0;
            rdata_q  <= 8'd0;
            rvalid_q <= 1'b0;
        end else begin
            a_s1     <= addr_q;
            a_s2     <= a_s1;
            rdata_q  <= mem[a_s2[9:0]];
            rvalid_q <= (a_s2 < wptr[9:0]);
        end
    end

endmodule
