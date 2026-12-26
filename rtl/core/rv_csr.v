//============================================================================
// rv_csr.v - 机器模式 CSR（最小可用集）
// 支持 mstatus/misa/mie/mtvec/mscratch/mepc/mcause/mtval/mip/mcycle/minstret
// 异常与 mret 优先级高于普通 CSR 写
//============================================================================
`include "riscv_defs.vh"

module rv_csr (
    input  wire        clk,
    input  wire        rst_n,

    // 来自 EX 级的 CSR 写
    input  wire        csr_we,
    input  wire [11:0] csr_addr,
    input  wire [31:0] csr_wdata,
    output reg  [31:0] csr_rdata,
    output reg         csr_legal,

    // 异常 / 中断 / 返回
    input  wire        trap,
    input  wire [31:0] trap_pc,
    input  wire [31:0] trap_cause,
    input  wire [31:0] trap_tval,
    input  wire        mret,

    // 提交计数
    input  wire        instret_inc,

    // 中断源（电平）
    input  wire        irq_timer,
    input  wire        irq_ext,

    // 暴露给 core
    output wire [31:0] mtvec_o,
    output wire [31:0] mepc_o,
    output wire        mstatus_mie,
    output wire        mie_mtie,
    output wire        mie_meie
);

    reg [31:0] mstatus;
    reg [31:0] mie_r;
    reg [31:0] mtvec;
    reg [31:0] mscratch;
    reg [31:0] mepc;
    reg [31:0] mcause;
    reg [31:0] mtval;
    reg [63:0] mcycle;
    reg [63:0] minstret;

    localparam [31:0] MISA_RV32IM = 32'h4000_1100;  // MXL=1, I(bit8), M(bit12)

    assign mtvec_o     = mtvec;
    assign mepc_o      = mepc;
    assign mstatus_mie = mstatus[3];
    assign mie_mtie    = mie_r[7];
    assign mie_meie    = mie_r[11];

    // ------------------------- 读 -------------------------
    always @(*) begin
        case (csr_addr)
            12'h300: csr_rdata = mstatus;
            12'h301: csr_rdata = MISA_RV32IM;
            12'h304: csr_rdata = mie_r;
            12'h305: csr_rdata = mtvec;
            12'h340: csr_rdata = mscratch;
            12'h341: csr_rdata = mepc;
            12'h342: csr_rdata = mcause;
            12'h343: csr_rdata = mtval;
            12'h344: csr_rdata = {20'd0, irq_ext, 3'd0, irq_timer, 7'd0};
            12'hB00: csr_rdata = mcycle[31:0];
            12'hB02: csr_rdata = minstret[31:0];
            12'hB80: csr_rdata = mcycle[63:32];
            12'hB82: csr_rdata = minstret[63:32];
            12'hF14: csr_rdata = 32'd0;              // mhartid
            default: csr_rdata = 32'd0;
        endcase
    end

    always @(*) begin
        case (csr_addr)
            12'h300, 12'h301, 12'h304, 12'h305, 12'h340, 12'h341,
            12'h342, 12'h343, 12'h344, 12'hB00, 12'hB02, 12'hB80,
            12'hB82, 12'hF14: csr_legal = 1'b1;
            default:          csr_legal = 1'b0;
        endcase
    end

    // ------------------------- 写 -------------------------
    // 同一拍内的仲裁：
    //   1) trap 优先——硬件异常/中断入栈，CSR 写被屏蔽（core 侧 ex_csr_we 已
    //      用 !trap_take 门控，此处显式 else-if 双保险）
    //   2) mret 次之——恢复 MPIE 并清 MPIE
    //   3) 其余情况接受 CSR 写
    // mstatus 的 bit3/bit7 仅由 trap/mret 硬件路径更新，CSR 写只能影响
    // 掩码内（0x0888）的位，三条路径互不覆盖。
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            mstatus  <= 32'd0;
            mie_r    <= 32'd0;
            mtvec    <= 32'd0;
            mscratch <= 32'd0;
            mepc     <= 32'd0;
            mcause   <= 32'd0;
            mtval    <= 32'd0;
            mcycle   <= 64'd0;
            minstret <= 64'd0;
        end else begin
            mcycle <= mcycle + 64'd1;
            if (instret_inc) minstret <= minstret + 64'd1;

            if (trap) begin
                mepc          <= trap_pc;
                mcause        <= trap_cause;
                mtval         <= trap_tval;
                mstatus[7]    <= mstatus[3];   // MPIE <= MIE
                mstatus[3]    <= 1'b0;         // MIE  <= 0
            end else if (mret) begin
                mstatus[3] <= mstatus[7];      // MIE <= MPIE
                mstatus[7] <= 1'b1;
            end else if (csr_we) begin
                case (csr_addr)
                    // mstatus: RV32 可写位仅 bit3(MIE)/bit7(MPIE)；
                    // bit12(SUM) 等其余位为 WPRI，软件写入值必须丢弃
                    12'h300: mstatus  <= csr_wdata & 32'h0000_0888;
                    12'h304: mie_r    <= csr_wdata & 32'h0000_0888;
                    12'h305: mtvec    <= {csr_wdata[31:2], 2'b00};
                    12'h340: mscratch <= csr_wdata;
                    12'h341: mepc     <= {csr_wdata[31:2], 2'b00};
                    12'h342: mcause   <= csr_wdata;
                    12'h343: mtval    <= csr_wdata;
                    12'h344: ;                     // mip 只读（由中断源驱动）
                    12'hB00: mcycle[31:0]   <= csr_wdata;
                    12'hB80: mcycle[63:32]  <= csr_wdata;
                    12'hB02: minstret[31:0] <= csr_wdata;
                    12'hB82: minstret[63:32]<= csr_wdata;
                    default: ;
                endcase
            end
        end
    end

endmodule
