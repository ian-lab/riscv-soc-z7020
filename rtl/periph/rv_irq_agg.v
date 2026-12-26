//============================================================================
// rv_irq_agg.v - P9 中断聚合器（PLIC-lite）：多源脉冲收集 -> 单线外部中断
//
// 背景：核只有 irq_timer / irq_ext 两根线（见 rv_csr.v），CLINT timer 保持
//   直连 irq_timer；其余事件源统一汇入本模块，聚合后单线接核 irq_ext。
//
// 寄存器映射（字地址，页 0xF020_0000，demux index 7）：
//   0x0  R/W1C: PENDING  bit i = 源 i 事件挂起（脉冲置位，写 1 清除，按字节选通）
//   0x4  RW    : ENABLE   bit i = 源 i 中断使能掩码（整字覆写）
//   0x8  R     : ID       常量 0x49414731（"IAG1"，读回即证明通路真实）
//   0xC  -     : 保留（读 0，写忽略，均 OKAY）
//
// 语义与约定：
//   * evt[i] 为单拍脉冲输入（高有效）；内部锁存进 pending_q（粘滞，W1C 前保持）。
//     同拍多源、背靠背脉冲各自独立锁存，不丢事件。
//   * irq_out = |(pending & enable)，电平输出接核 irq_ext（mie bit11 MEIE 门控）。
//   * 固定优先级 = 位序（bit0 最高）；软件按位序扫描 pending&enable 分发，
//     处理完 W1C 清对应位。无 claim 协议——单 hart 机器模式不需要。
//   * 复位 pending=0 / enable=0：上电不误触发（rv_clint mtimecmp 同款纪律）。
//   * N_SRC ∈ [1,31]（rd_mux 零扩展复制计数要求非零）。
//   * 首批源分配（N_SRC=8，用 5 留 3）：
//       bit0 UART_RX     rv_uart.irq（rx_valid && ctrl[0]；设备级+控制器级双重使能）
//       bit1 DMA         rv_dma.irq_pulse（done/err 置位沿 OR；成败读 STATUS 区分）
//       bit2 MAILBOX     rv_gp0_mailbox.evt_pulse（GP0 侧写 PS_SEQ_W 属主拍）
//       bit3 CACHE_MAINT riscv_soc cache FSM dc_maint_status bit1 上升沿
//       bit4 GPIO_EDGE   rv_gpio.irq_edge（key 任意变化，两级同步）
//       bit5..7 保留（顶层接 0）
//============================================================================
`timescale 1ns/1ps
module rv_irq_agg #(
    parameter integer N_SRC = 8
)(
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- AXI4-Lite 从口 ----------------
    input  wire [31:0] awaddr,
    input  wire        awvalid,
    output wire        awready,
    input  wire [31:0] wdata,
    input  wire [3:0]  wstrb,
    input  wire        wvalid,
    output wire        wready,
    output wire [1:0]  bresp,
    output wire        bvalid,
    input  wire        bready,
    input  wire [31:0] araddr,
    input  wire        arvalid,
    output wire        arready,
    output wire [31:0] rdata,
    output wire [1:0]  rresp,
    output wire        rvalid,
    input  wire        rready,

    // ---------------- 事件输入（单拍脉冲，高有效） ----------------
    input  wire [N_SRC-1:0] evt,

    // ---------------- 聚合中断输出（电平，接核 irq_ext） ----------------
    output wire        irq_out
);

    localparam [31:0] ID_VALUE = 32'h4941_4731;    // "IAG1"

    wire        wr_pulse, rd_pulse;
    wire [1:0]  wr_idx, rd_idx;
    wire [31:0] wr_data;
    wire [3:0]  wr_be;
    reg  [31:0] rd_mux;

    reg  [N_SRC-1:0] pending_q, enable_q;

    integer si;

    //------------------------------------------------------------------
    // 读数据多路选择（rd_idx 在响应期间保持，csr_slv 契约）
    //------------------------------------------------------------------
    always @(*) begin
        case (rd_idx)
            2'd0:    rd_mux = {{(32-N_SRC){1'b0}}, pending_q};
            2'd1:    rd_mux = {{(32-N_SRC){1'b0}}, enable_q};
            2'd2:    rd_mux = ID_VALUE;
            default: rd_mux = 32'd0;
        endcase
    end

    assign irq_out = |(pending_q & enable_q);

    //------------------------------------------------------------------
    // W1C 清除向量：仅字节选通命中且数据位为 1 的位参与清除
    //------------------------------------------------------------------
    function [31:0] w1c_mask;
        input [31:0] d;
        input [3:0]  be;
        integer k;
        reg [31:0] m;
        begin
            m = 32'd0;
            for (k = 0; k < 32; k = k + 1)
                if (k < N_SRC) m[k] = be[k/8] & d[k];
            w1c_mask = m;
        end
    endfunction

    wire [31:0] w1c_vec = w1c_mask(wr_data, wr_be);

    rv_axi_lite_csr_slv u_csr (
        .clk      (clk),
        .rst_n    (rst_n),
        .awaddr   (awaddr),
        .awvalid  (awvalid),
        .awready  (awready),
        .wdata    (wdata),
        .wstrb    (wstrb),
        .wvalid   (wvalid),
        .wready   (wready),
        .bresp    (bresp),
        .bvalid   (bvalid),
        .bready   (bready),
        .araddr   (araddr),
        .arvalid  (arvalid),
        .arready  (arready),
        .rdata    (rdata),
        .rresp    (rresp),
        .rvalid   (rvalid),
        .rready   (rready),
        .wr_pulse (wr_pulse),
        .wr_idx   (wr_idx),
        .wr_data  (wr_data),
        .wr_be    (wr_be),
        .rd_idx   (rd_idx),
        .rd_pulse (rd_pulse),
        .rd_data  (rd_mux)
    );

    //------------------------------------------------------------------
    // PENDING：事件脉冲置位（粘滞）；写 1 按字节选通清除（W1C）。
    //         同拍置位与清除同 bit 时置位胜出——事件不丢。
    // ENABLE ：整字覆写（软件约定恒整字写）。
    //------------------------------------------------------------------
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            pending_q <= {N_SRC{1'b0}};
            enable_q  <= {N_SRC{1'b0}};
        end else begin
            if (wr_pulse && (wr_idx == 2'd0))
                pending_q <= pending_q & ~w1c_vec[N_SRC-1:0];
            if (wr_pulse && (wr_idx == 2'd1))
                enable_q <= wr_data[N_SRC-1:0];
            for (si = 0; si < N_SRC; si = si + 1)
                if (evt[si]) pending_q[si] <= 1'b1;
        end
    end

endmodule
