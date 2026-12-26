//============================================================================
// rv_uart.v - 115200 8N1 UART（AXI4-Lite 寄存器接口）
//
// 寄存器（字地址）：
//   0x0  W: TX 数据（取低 8 位）  R: RX 数据（读取即弹出）
//   0x4  R: 状态  bit0 = rx_valid, bit1 = tx_busy
//   0x8  RW: 控制 bit0 = rx_irq_en
//   0xC  RW: 波特率分频值（50 MHz / 115200 ≈ 434）
//
// 接收：检测起始位下降沿后延时半位采样，逐位取中点，避免偏沿。
// 发送：起始位 -> 8 数据位（LSB 先）-> 停止位。
//============================================================================
module rv_uart #(
    parameter [15:0] DIV_DEFAULT = 16'd434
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

    // ---------------- 串口引脚 ----------------
    input  wire        uart_rx,
    output wire        uart_tx,
    output wire        irq
);

    //========================================================================
    // AXI 寄存器接口
    //========================================================================
    wire        wr_pulse, rd_pulse;
    wire [1:0]  wr_idx, rd_idx;
    wire [31:0] wr_data;
    wire [3:0]  wr_be;

    reg [31:0]  rd_mux;        // 必须在实例化前声明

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

    //========================================================================
    // 寄存器
    //========================================================================
    reg [15:0] div_q;
    reg [31:0] ctrl_q;
    reg [7:0]  rx_data;
    reg        rx_valid;
    reg        tx_busy;

    wire [31:0] status = {30'd0, tx_busy, rx_valid};

    always @(*) begin
        case (rd_idx)
            2'd0:    rd_mux = {24'd0, rx_data};
            2'd1:    rd_mux = status;
            2'd2:    rd_mux = ctrl_q;
            default: rd_mux = {16'd0, div_q};
        endcase
    end

    //========================================================================
    // 发送
    //========================================================================
    reg [8:0]  tx_sr;          // {停止位, d7..d0}
    reg [3:0]  tx_bit;
    reg [15:0] tx_cnt;
    reg        tx_line;

    // 1 字节保持寄存器：忙时缓存待发字节，空闲自动发出
    reg [7:0]  tx_hold;
    reg        tx_hold_v;

    assign uart_tx = tx_line;

    //========================================================================
    // 接收
    //========================================================================
    localparam [1:0] RX_IDLE = 2'd0, RX_START = 2'd1,
                     RX_DATA = 2'd2, RX_STOP  = 2'd3;

    reg [1:0]  rx_st;
    reg [15:0] rx_cnt;
    reg [2:0]  rx_bit;
    reg [7:0]  rx_sr;

    //========================================================================
    // 主状态机
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            div_q    <= DIV_DEFAULT;
            ctrl_q   <= 32'd0;
            rx_data  <= 8'd0;
            rx_valid <= 1'b0;
            tx_busy  <= 1'b0;
            tx_sr    <= 9'd0;
            tx_bit   <= 4'd0;
            tx_cnt   <= 16'd0;
            tx_line  <= 1'b1;
            tx_hold  <= 8'd0;
            tx_hold_v<= 1'b0;
            rx_st    <= RX_IDLE;
            rx_cnt   <= 16'd0;
            rx_bit   <= 3'd0;
            rx_sr    <= 8'd0;
        end else begin
            //================================================================
            // 发送引擎：空闲时自动发出保持寄存器中的字节
            // （放在写处理之前，写处理的赋值优先级更高）
            //================================================================
            if (!tx_busy && tx_hold_v) begin
                tx_sr     <= {1'b1, tx_hold};
                tx_bit    <= 4'd0;
                tx_cnt    <= div_q - 16'd1;
                tx_busy   <= 1'b1;
                tx_line   <= 1'b0;                // 起始位
                tx_hold_v <= 1'b0;
            end

            //================================================================
            // 寄存器写
            //================================================================
            if (wr_pulse) begin
                case (wr_idx)
                    2'd0: begin                       // 发送：进保持寄存器
                        tx_hold   <= wr_data[7:0];
                        tx_hold_v <= 1'b1;
                    end
                    2'd2: ctrl_q <= wr_data;
                    2'd3: div_q  <= (wr_data[15:0] == 16'd0) ? 16'd1 : wr_data[15:0];
                    default: ;
                endcase
            end

            // 读 RX 数据即弹出
            if (rd_pulse && (rd_idx == 2'd0)) rx_valid <= 1'b0;

            // 新数据覆盖旧数据（不阻塞）
            if (rx_st == RX_STOP && rx_cnt == 16'd0 && uart_rx) begin
                rx_data  <= rx_sr;
                rx_valid <= 1'b1;
            end

            //================================================================
            // 发送移位
            //================================================================
            if (tx_busy) begin
                if (tx_cnt == 16'd0) begin
                    tx_cnt <= div_q - 16'd1;
                    // bit0..7 = 数据位，bit8 = 停止位起始，bit9 = 停止位结束
                    // busy 必须保持到停止位走完，否则软件会立刻发下一字节把停止位压没
                    if (tx_bit == 4'd9) begin
                        tx_busy <= 1'b0;
                        tx_line <= 1'b1;
                    end else if (tx_bit == 4'd8) begin
                        tx_line <= 1'b1;
                        tx_bit  <= 4'd9;
                    end else begin
                        tx_line <= tx_sr[0];
                        tx_sr   <= {1'b0, tx_sr[8:1]};
                        tx_bit  <= tx_bit + 4'd1;
                    end
                end else begin
                    tx_cnt <= tx_cnt - 16'd1;
                end
            end

            //================================================================
            // 接收移位
            //================================================================
            case (rx_st)
                RX_IDLE: begin
                    if (!uart_rx) begin
                        rx_cnt <= (div_q >> 1);   // 半位后采样起始位
                        rx_st  <= RX_START;
                    end
                end

                RX_START: begin
                    if (rx_cnt == 16'd0) begin
                        if (!uart_rx) begin
                            rx_cnt <= div_q - 16'd1;
                            rx_bit <= 3'd0;
                            rx_st  <= RX_DATA;
                        end else begin
                            rx_st  <= RX_IDLE;    // 毛刺，放弃
                        end
                    end else begin
                        rx_cnt <= rx_cnt - 16'd1;
                    end
                end

                RX_DATA: begin
                    if (rx_cnt == 16'd0) begin
                        rx_sr  <= {uart_rx, rx_sr[7:1]};
                        rx_cnt <= div_q - 16'd1;
                        if (rx_bit == 3'd7) rx_st <= RX_STOP;
                        else                rx_bit <= rx_bit + 3'd1;
                    end else begin
                        rx_cnt <= rx_cnt - 16'd1;
                    end
                end

                RX_STOP: begin
                    if (rx_cnt == 16'd0) rx_st <= RX_IDLE;
                    else                 rx_cnt <= rx_cnt - 16'd1;
                end
            endcase
        end
    end

    assign irq = rx_valid && ctrl_q[0];

endmodule
