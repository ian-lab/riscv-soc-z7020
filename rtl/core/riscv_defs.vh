//============================================================================
// riscv_defs.vh - RV32IM 公共编码定义
// 仅使用 Verilog-2001 子集，保证 Vivado 2018.3 与 VCS 均无兼容问题
//============================================================================
`ifndef RISCV_DEFS_VH
`define RISCV_DEFS_VH

// ------------------------- opcode -------------------------
`define OPC_LUI     7'b0110111
`define OPC_AUIPC   7'b0010111
`define OPC_JAL     7'b1101111
`define OPC_JALR    7'b1100111
`define OPC_BRANCH  7'b1100011
`define OPC_LOAD    7'b0000011
`define OPC_STORE   7'b0100011
`define OPC_IMM     7'b0010011
`define OPC_REG     7'b0110011
`define OPC_FENCE   7'b0001111
`define OPC_SYSTEM  7'b1110011

// ------------------------- ALU op -------------------------
`define ALU_ADD     4'd0
`define ALU_SUB     4'd1
`define ALU_SLL     4'd2
`define ALU_SLT     4'd3
`define ALU_SLTU    4'd4
`define ALU_XOR     4'd5
`define ALU_SRL     4'd6
`define ALU_SRA     4'd7
`define ALU_OR      4'd8
`define ALU_AND     4'd9
`define ALU_PASSB   4'd10

// ------------------------- muldiv op -------------------------
`define MD_MUL      3'd0
`define MD_MULH     3'd1
`define MD_MULHSU   3'd2
`define MD_MULHU    3'd3
`define MD_DIV      3'd4
`define MD_DIVU     3'd5
`define MD_REM      3'd6
`define MD_REMU     3'd7

// ------------------------- wb_sel -------------------------
`define WB_ALU      2'd0
`define WB_MEM      2'd1
`define WB_PC4      2'd2
`define WB_CSR      2'd3

// ------------------------- csr op -------------------------
`define CSR_RW      2'b01
`define CSR_RS      2'b10
`define CSR_RC      2'b11

// ------------------------- ctrl 位域 -------------------------
// [3:0]   alu_op
// [5:4]   wb_sel
// [6]     reg_we
// [7]     is_load
// [8]     is_store
// [9]     is_branch
// [10]    is_jal
// [11]    is_jalr
// [12]    alu_src_a_pc
// [13]    alu_src_b_imm
// [14]    csr_we
// [15]    csr_imm
// [16]    is_mret
// [17]    is_ecall
// [18]    is_ebreak
// [19]    illegal
// [20]    is_muldiv
// [22:21] csr_op
// [25:23] muldiv_op
// [26]    is_csr

// ------------------------- 异常原因 -------------------------
`define CAUSE_INSTR_MISALIGN  32'd0
`define CAUSE_ILLEGAL         32'd2
`define CAUSE_BREAKPOINT      32'd3
`define CAUSE_LOAD_MISALIGN   32'd4
`define CAUSE_STORE_MISALIGN  32'd6
`define CAUSE_ECALL_M         32'd11
`define CAUSE_IRQ_TIMER       32'h8000_0007
`define CAUSE_IRQ_EXT         32'h8000_000B

`endif
