//============================================================================
// rv_decoder.v - RV32IM 指令译码
// 输出统一的 ctrl 控制字与立即数；ctrl 位域见 riscv_defs.vh
//============================================================================
`include "riscv_defs.vh"

module rv_decoder (
    input  wire [31:0] instr,
    output reg  [31:0] ctrl,
    output reg  [31:0] imm
);

    wire [6:0] opc = instr[6:0];
    wire [2:0] f3  = instr[14:12];
    wire [6:0] f7  = instr[31:25];
    wire [4:0] rs1 = instr[19:15];

    // ------------------------- 立即数 -------------------------
    always @(*) begin
        case (opc)
            `OPC_LUI, `OPC_AUIPC:
                imm = {instr[31:12], 12'b0};
            `OPC_JAL:
                imm = {{12{instr[31]}}, instr[19:12], instr[20], instr[30:21], 1'b0};
            `OPC_BRANCH:
                imm = {{20{instr[31]}}, instr[7], instr[30:25], instr[11:8], 1'b0};
            `OPC_STORE:
                imm = {{20{instr[31]}}, instr[31:25], instr[11:7]};
            `OPC_IMM, `OPC_JALR, `OPC_LOAD:
                imm = {{20{instr[31]}}, instr[31:20]};
            `OPC_FENCE:
                // FENCE/FENCE.I 无立即数语义，强制 imm=0（避免 funct3 被误当偏移）
                imm = 32'd0;
            `OPC_SYSTEM:
                imm = {{20{instr[31]}}, instr[31:20]};   // zimm 占 [19:15]
            default:
                imm = {{20{instr[31]}}, instr[31:20]};
        endcase
    end

    // ------------------------- 控制字 -------------------------
    // 默认：全零（即一条无副作用指令）
    localparam [31:0] CTRL_NOP = 32'h0;

    always @(*) begin
        ctrl = CTRL_NOP;

        case (opc)
            // ------------------------------------------------ LUI
            `OPC_LUI: begin
                ctrl[3:0]  = `ALU_PASSB;
                ctrl[5:4]  = `WB_ALU;
                ctrl[6]    = 1'b1;          // reg_we
                ctrl[13]   = 1'b1;          // src_b = imm
            end

            // ------------------------------------------------ AUIPC
            `OPC_AUIPC: begin
                ctrl[3:0]  = `ALU_ADD;
                ctrl[5:4]  = `WB_ALU;
                ctrl[6]    = 1'b1;
                ctrl[12]   = 1'b1;          // src_a = pc
                ctrl[13]   = 1'b1;
            end

            // ------------------------------------------------ JAL
            `OPC_JAL: begin
                ctrl[3:0]  = `ALU_ADD;
                ctrl[5:4]  = `WB_PC4;
                ctrl[6]    = 1'b1;
                ctrl[10]   = 1'b1;          // is_jal
                ctrl[12]   = 1'b1;
                ctrl[13]   = 1'b1;
            end

            // ------------------------------------------------ JALR
            `OPC_JALR: begin
                if (f3 == 3'b000) begin
                    ctrl[3:0] = `ALU_ADD;
                    ctrl[5:4] = `WB_PC4;
                    ctrl[6]   = 1'b1;
                    ctrl[11]  = 1'b1;       // is_jalr
                    ctrl[13]  = 1'b1;
                end else begin
                    ctrl[19]  = 1'b1;       // illegal
                end
            end

            // ------------------------------------------------ BRANCH
            `OPC_BRANCH: begin
                if (f3 == 3'b010 || f3 == 3'b011) begin
                    ctrl[19] = 1'b1;
                end else begin
                    ctrl[3:0] = `ALU_ADD;
                    ctrl[9]   = 1'b1;       // is_branch
                    ctrl[12]  = 1'b1;
                    ctrl[13]  = 1'b1;
                end
            end

            // ------------------------------------------------ LOAD
            `OPC_LOAD: begin
                if (f3 == 3'b011) begin
                    ctrl[19] = 1'b1;
                end else begin
                    ctrl[3:0] = `ALU_ADD;
                    ctrl[5:4] = `WB_MEM;
                    ctrl[6]   = 1'b1;
                    ctrl[7]   = 1'b1;       // is_load
                    ctrl[13]  = 1'b1;
                    // f3: 000=LB 001=LH 010=LW/100=LBU/101=LHU
                    // 符号/零扩展区分在 riscv_core 的 wb_load_ext 按 f3 完成，
                    // 此处无需额外标志
                end
            end

            // ------------------------------------------------ STORE
            `OPC_STORE: begin
                if (f3 == 3'b011) begin
                    ctrl[19] = 1'b1;
                end else begin
                    ctrl[3:0] = `ALU_ADD;
                    ctrl[8]   = 1'b1;       // is_store
                    ctrl[13]  = 1'b1;
                end
            end

            // ------------------------------------------------ OP-IMM
            `OPC_IMM: begin
                ctrl[5:4] = `WB_ALU;
                ctrl[6]   = 1'b1;
                ctrl[13]  = 1'b1;
                case (f3)
                    3'b000: ctrl[3:0] = `ALU_ADD;
                    3'b010: ctrl[3:0] = `ALU_SLT;
                    3'b011: ctrl[3:0] = `ALU_SLTU;
                    3'b100: ctrl[3:0] = `ALU_XOR;
                    3'b110: ctrl[3:0] = `ALU_OR;
                    3'b111: ctrl[3:0] = `ALU_AND;
                    3'b001: begin
                        if (f7 == 7'b0000000) ctrl[3:0] = `ALU_SLL;
                        else ctrl[19] = 1'b1;
                    end
                    3'b101: begin
                        if (f7 == 7'b0100000)     ctrl[3:0] = `ALU_SRA;
                        else if (f7 == 7'b0000000) ctrl[3:0] = `ALU_SRL;
                        else ctrl[19] = 1'b1;
                    end
                    default: ctrl[19] = 1'b1;
                endcase
            end

            // ------------------------------------------------ OP (REG)
            `OPC_REG: begin
                ctrl[5:4] = `WB_ALU;
                ctrl[6]   = 1'b1;
                if (f7 == 7'b0000001) begin
                    // -------- M 扩展 --------
                    ctrl[20]     = 1'b1;
                    ctrl[6]      = 1'b1;
                    case (f3)
                        3'b000: ctrl[25:23] = `MD_MUL;
                        3'b001: ctrl[25:23] = `MD_MULH;
                        3'b010: ctrl[25:23] = `MD_MULHSU;
                        3'b011: ctrl[25:23] = `MD_MULHU;
                        3'b100: ctrl[25:23] = `MD_DIV;
                        3'b101: ctrl[25:23] = `MD_DIVU;
                        3'b110: ctrl[25:23] = `MD_REM;
                        3'b111: ctrl[25:23] = `MD_REMU;
                        default: ctrl[19] = 1'b1;
                    endcase
                end else if (f7 == 7'b0000000 || f7 == 7'b0100000) begin
                    case (f3)
                        3'b000: ctrl[3:0] = (f7 == 7'b0100000) ? `ALU_SUB : `ALU_ADD;
                        3'b001: ctrl[3:0] = (f7 == 7'b0100000) ? `ALU_SLL : `ALU_SLL;
                        3'b010: ctrl[3:0] = `ALU_SLT;
                        3'b011: ctrl[3:0] = `ALU_SLTU;
                        3'b100: ctrl[3:0] = `ALU_XOR;
                        3'b101: ctrl[3:0] = (f7 == 7'b0100000) ? `ALU_SRA : `ALU_SRL;
                        3'b110: ctrl[3:0] = `ALU_OR;
                        3'b111: ctrl[3:0] = `ALU_AND;
                    endcase
                    if (f7 == 7'b0100000 && f3 != 3'b000 && f3 != 3'b101)
                        ctrl[19] = 1'b1;    // SUB/SRA 之外的 - 编码非法
                end else begin
                    ctrl[19] = 1'b1;
                end
            end

            // ------------------------------------------------ FENCE / FENCE.I
            `OPC_FENCE: begin
                // 单核无 cache，按 NOP 处理
                ctrl = CTRL_NOP;
            end

            // ------------------------------------------------ SYSTEM
            `OPC_SYSTEM: begin
                if (f3 == 3'b000) begin
                    if (instr[31:20] == 12'h000) begin
                        ctrl[17] = 1'b1;               // ecall
                    end else if (instr[31:20] == 12'h001) begin
                        ctrl[18] = 1'b1;               // ebreak
                    end else if (instr[31:20] == 12'h302) begin
                        ctrl[16] = 1'b1;               // mret
                    end else begin
                        ctrl[19] = 1'b1;
                    end
                end else if (f3 == 3'b001 || f3 == 3'b010 || f3 == 3'b011 ||
                             f3 == 3'b101 || f3 == 3'b110 || f3 == 3'b111) begin
                    ctrl[14]    = 1'b1;                                 // csr_we (条件)
                    ctrl[6]     = 1'b1;                                 // reg_we
                    ctrl[5:4]   = `WB_CSR;
                    ctrl[26]    = 1'b1;                                 // is_csr
                    ctrl[22:21] = (f3[1:0] == 2'b01) ? `CSR_RW :
                                  (f3[1:0] == 2'b10) ? `CSR_RS : `CSR_RC;
                    ctrl[15]    = f3[2];                                // 立即数形式
                    // CSRRS/CSRRC 且 rs1==0 时不写
                    if (f3[1:0] != 2'b01 && rs1 == 5'd0)
                        ctrl[14] = 1'b0;
                end else begin
                    ctrl[19] = 1'b1;
                end
            end

            default: ctrl = CTRL_NOP;
        endcase
    end

endmodule
