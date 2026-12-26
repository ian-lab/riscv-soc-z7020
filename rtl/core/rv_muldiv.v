//============================================================================
// rv_muldiv.v - M 扩展：组合乘法 + 33 周期恢复余数除法
// 除法对上游表现为 busy/done 握手，由 core 在 EX 级挂起流水线
//============================================================================
`include "riscv_defs.vh"

module rv_muldiv (
    input  wire        clk,
    input  wire        rst_n,
    input  wire        start,        // 单周期脉冲，启动一次除法
    input  wire [2:0]  op,
    input  wire [31:0] a,
    input  wire [31:0] b,
    output wire [31:0] mul_out,
    output reg  [31:0] div_out,
    output wire        busy,
    output wire        done
);

    wire is_signed_op = (op == `MD_DIV) || (op == `MD_REM);
    wire want_rem     = (op == `MD_REM) || (op == `MD_REMU);

    // ------------------------- 乘法（组合） -------------------------
    // 注意：$signed 与 $unsigned 混用会把整个表达式退化为无符号，必须先零/符号扩展
    wire [63:0] mul_ss = $signed(a) * $signed(b);
    wire [63:0] mul_su = $signed({{32{a[31]}}, a}) * $signed({32'd0, b});
    wire [63:0] mul_uu = $unsigned(a) * $unsigned(b);

    reg [31:0] mul_r;
    always @(*) begin
        case (op)
            `MD_MUL:    mul_r = mul_uu[31:0];
            `MD_MULH:   mul_r = mul_ss[63:32];
            `MD_MULHSU: mul_r = mul_su[63:32];
            `MD_MULHU:  mul_r = mul_uu[63:32];
            default:    mul_r = mul_uu[31:0];
        endcase
    end
    assign mul_out = mul_r;

    // ------------------------- 除法（时序） -------------------------
    localparam S_IDLE = 2'd0;
    localparam S_RUN  = 2'd1;
    localparam S_DONE = 2'd2;

    reg [1:0]  state;
    reg [5:0]  cnt;
    reg [32:0] rem;
    reg [31:0] quo;
    reg [31:0] sr;            // 被除数移位寄存器
    reg [31:0] dsr;           // 除数
    reg        r_sign;        // 余数符号（与被除数一致）
    reg        q_sign;        // 商符号
    reg [31:0] zero_q;        // 除零时的商
    reg [31:0] zero_r;        // 除零时的余数
    reg        div_zero;

    // 取绝对值（对最小负数同样成立：-(-2^31) 仍为 2^31 的位模式）
    wire [31:0] a_mag = (is_signed_op && a[31]) ? (~a + 32'd1) : a;
    wire [31:0] b_mag = (is_signed_op && b[31]) ? (~b + 32'd1) : b;

    assign busy = (state == S_RUN);
    assign done = (state == S_DONE);

    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            state     <= S_IDLE;
            cnt       <= 6'd0;
            rem       <= 33'd0;
            quo       <= 32'd0;
            sr        <= 32'd0;
            dsr       <= 32'd0;
            r_sign    <= 1'b0;
            q_sign    <= 1'b0;
            zero_q    <= 32'd0;
            zero_r    <= 32'd0;
            div_zero  <= 1'b0;
            div_out   <= 32'd0;
        end else begin
            case (state)
                S_IDLE: begin
                    if (start) begin
                        sr    <= a_mag;
                        dsr   <= b_mag;
                        rem   <= 33'd0;
                        quo   <= 32'd0;
                        cnt   <= 6'd0;
                        r_sign <= is_signed_op && a[31];
                        q_sign <= is_signed_op && (a[31] ^ b[31]);
                        div_zero <= (b_mag == 32'd0);
                        zero_q <= 32'hFFFF_FFFF;
                        zero_r <= a;
                        state <= S_RUN;
                    end
                end

                S_RUN: begin
                    if (div_zero) begin
                        // 除零：商 = 全 1，余数 = 被除数（结果与状态同拍给出）
                        div_out <= want_rem ? zero_r : zero_q;
                        state   <= S_DONE;
                    end else if (cnt == 6'd32) begin
                        div_out <= want_rem
                                 ? (r_sign ? (~rem[31:0] + 32'd1) : rem[31:0])
                                 : (q_sign ? (~quo + 32'd1) : quo);
                        state <= S_DONE;
                    end else begin
                        // 恢复余数法：先左移移入被除数最高位，再试减
                        if ({rem[31:0], sr[31]} >= {1'b0, dsr}) begin
                            rem <= {rem[31:0], sr[31]} - {1'b0, dsr};
                            quo <= {quo[30:0], 1'b1};
                        end else begin
                            rem <= {rem[31:0], sr[31]};
                            quo <= {quo[30:0], 1'b0};
                        end
                        sr  <= {sr[30:0], 1'b0};
                        cnt <= cnt + 6'd1;
                    end
                end

                S_DONE: begin
                    state <= S_IDLE;
                end

                default: state <= S_IDLE;
            endcase
        end
    end

endmodule
