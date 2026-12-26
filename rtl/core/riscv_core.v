//============================================================================
// riscv_core.v - RV32IM 五级流水顺序单核
//
//   IF -> ID -> EX -> MEM -> WB
//
// 特性：
//   * RV32I 全集 + M 扩展（乘法组合，除法 33 周期串行）
//   * EX/MEM、MEM/WB 前递；load-use 单周期停顿
//   * 分支在 EX 级判决，代价 2 拍
//   * 支持 ecall/ebreak/非法指令/地址非对齐异常，机器模式 timer/ext 中断
//
// 存储接口：
//   imem: 固定 1 拍延迟（地址本拍给出，数据下拍有效），对应 BRAM 输出寄存
//   dmem: req 脉冲 + ack 完成握手，支持可变延迟外设
//============================================================================
`include "riscv_defs.vh"

module riscv_core #(
    parameter [31:0] RESET_PC = 32'h0000_0000
)(
    input  wire        clk,
    input  wire        rst_n,

    // ---------------- 指令侧存储（固定 1 拍延迟） ----------------
    output wire [31:0] imem_addr,
    input  wire [31:0] imem_rdata,

    // ---------------- 数据侧总线（req/ack 握手） ----------------
    output wire [31:0] dmem_addr,
    output wire        dmem_req,
    output wire        dmem_we,
    output wire [3:0]  dmem_be,
    output wire [31:0] dmem_wdata,
    input  wire        dmem_ack,
    input  wire [31:0] dmem_rdata,

    // ---------------- 中断 ----------------
    input  wire        irq_timer,
    input  wire        irq_ext,

    // ---------------- 提交轨迹（对拍 / 调试） ----------------
    output wire        commit_valid,
    output wire [31:0] commit_pc,
    output wire [31:0] commit_instr,
    output wire        commit_rd_we,
    output wire [4:0]  commit_rd,
    output wire [31:0] commit_rd_data
);

    //========================================================================
    // 声明区
    //========================================================================
    // IF
    reg  [31:0] fetch_addr;
    reg         f_pres;            // 上一拍发出过取指地址（数据本拍到达）
    reg  [31:0] f_pres_pc;
    reg  [31:0] fb_pc    [0:1];    // 2 深度取指队列（按发出地址打标签）
    reg  [31:0] fb_instr [0:1];
    reg  [1:0]  fb_cnt;
    reg         fb_head;
    reg         if_valid;
    reg  [31:0] if_pc, if_instr;

    // ID
    wire [31:0] dec_ctrl, dec_imm;
    wire [4:0]  dec_rs1, dec_rs2;
    wire [31:0] rf_rdata1, rf_rdata2;

    // ID/EX
    reg         dx_valid;
    reg  [31:0] dx_pc, dx_instr, dx_ctrl, dx_imm, dx_rs1, dx_rs2;
    wire [4:0]  dx_rs1_idx, dx_rs2_idx, dx_rd_idx;
    wire [2:0]  dx_mdop;

    // EX
    wire [31:0] ex_csr_rdata;
    wire        ex_csr_legal;
    wire [31:0] fwd_rs1, fwd_rs2;
    wire [31:0] ex_src_a, ex_src_b, ex_alu_y;
    wire [31:0] ex_mul_out, ex_div_out;
    wire        ex_muldiv_busy, ex_muldiv_done, ex_div_start;
    reg         ex_div_start_q;
    wire [31:0] ex_md_result, ex_result;
    wire [2:0]  ex_br_f3;
    wire        ex_br_eq, ex_br_lt, ex_br_ltu;
    reg         ex_br_cond;
    wire        ex_taken;
    wire [31:0] ex_target;
    wire [1:0]  ex_addr_lo;
    wire        ex_is_load, ex_is_store, ex_misalign, ex_is_csr;
    wire        ex_illegal_csr, ex_exc, ex_mret, trap_take, flush;
    wire [31:0] trap_cause, trap_tval, redirect_pc;
    wire        irq_timer_ack, irq_ext_ack, irq_take;

    // CSR
    wire [31:0] mtvec_i, mepc_i;
    wire        mstatus_mie_en, mie_mtie_en, mie_meie_en;
    reg  [31:0] ex_csr_wdata;
    reg         ex_csr_we;

    // EX/MEM
    reg         me_valid;
    reg  [31:0] me_pc, me_instr, me_ctrl, me_result, me_store_data, me_csr_rdata;
    reg  [31:0] me_rdata;
    reg  [31:0] me_fwd_data;      // EX/MEM 前递源（写回值，区别于访存地址）
    reg         me_started, me_done;
    reg  [3:0]  me_be;
    reg  [31:0] me_wdata;
    wire [4:0]  me_rd_idx;
    wire        me_is_load, me_is_store, me_is_access, me_issue;

    // MEM/WB
    reg         wb_valid, wb_new;
    reg  [31:0] wb_pc, wb_instr, wb_ctrl, wb_alu, wb_rdata, wb_csr_rdata;
    wire [4:0]  wb_rd_idx;
    wire [1:0]  wb_off;
    wire [31:0] wb_word;
    reg  [31:0] wb_load_ext;
    reg  [31:0] wb_value;
    wire        wb_we;

    // 冲突
    wire load_use, mem_wait, ex_busy, stall_front, stall_me;

    //========================================================================
    // IF：固定 1 拍延迟取指
    //========================================================================
    assign imem_addr = fetch_addr;

    // 取指队列反压：占用 + 在途 - 本拍弹出 < 2
    wire fb_pop  = !stall_front && (fb_cnt != 2'd0);
    wire [2:0] fb_occ = {1'b0, fb_cnt} + (f_pres ? 3'd1 : 3'd0) - (fb_pop ? 3'd1 : 3'd0);
    wire f_issue = rst_n && !flush && (fb_occ < 3'd2);
    wire [0:0] fb_wr_idx = fb_head ^ fb_cnt[0];

    //========================================================================
    // ID：译码 + 寄存器堆读
    //========================================================================
    rv_decoder u_dec (
        .instr (if_instr),
        .ctrl  (dec_ctrl),
        .imm   (dec_imm)
    );

    assign dec_rs1 = if_instr[19:15];
    assign dec_rs2 = if_instr[24:20];

    //========================================================================
    // ID/EX
    //========================================================================
    assign dx_rs1_idx = dx_instr[19:15];
    assign dx_rs2_idx = dx_instr[24:20];
    assign dx_rd_idx  = dx_instr[11:7];
    assign dx_mdop     = dx_ctrl[25:23];

    //========================================================================
    // EX
    //========================================================================
    assign ex_src_a = dx_ctrl[12] ? dx_pc  : fwd_rs1;
    assign ex_src_b = dx_ctrl[13] ? dx_imm : fwd_rs2;

    rv_alu u_alu (
        .op (dx_ctrl[3:0]),
        .a  (ex_src_a),
        .b  (ex_src_b),
        .y  (ex_alu_y)
    );

    wire ex_is_muldiv = dx_valid && dx_ctrl[20];
    wire ex_is_divop  = ex_is_muldiv && dx_mdop[2];

    assign ex_div_start = ex_is_divop && !ex_div_start_q;

    rv_muldiv u_muldiv (
        .clk     (clk),
        .rst_n   (rst_n),
        .start   (ex_div_start),
        .op      (dx_mdop),
        .a       (fwd_rs1),
        .b       (fwd_rs2),
        .mul_out (ex_mul_out),
        .div_out (ex_div_out),
        .busy    (ex_muldiv_busy),
        .done    (ex_muldiv_done)
    );

    assign ex_md_result = (dx_mdop < 3'd4) ? ex_mul_out : ex_div_out;
    assign ex_result    = dx_ctrl[20] ? ex_md_result : ex_alu_y;

    // EX 级最终写回值（供 EX/MEM 前递使用；load 数据此时尚不可得，单独排除）
    reg [31:0] ex_wb_value;
    always @(*) begin
        case (dx_ctrl[5:4])
            `WB_CSR: ex_wb_value = ex_csr_rdata;
            `WB_PC4: ex_wb_value = dx_pc + 32'd4;
            default: ex_wb_value = ex_result;
        endcase
    end

    // ------------------------- 分支 -------------------------
    assign ex_br_f3  = dx_instr[14:12];
    assign ex_br_eq  = (fwd_rs1 == fwd_rs2);
    assign ex_br_lt  = ($signed(fwd_rs1) < $signed(fwd_rs2));
    assign ex_br_ltu = (fwd_rs1 < fwd_rs2);

    // 分支条件（RV32I 六个编码全部实现）：
    //   000 BEQ / 001 BNE / 010 BLT(保留→译码非法) / 011 BGE(保留→译码非法)
    //   100 BLT / 101 BGE / 110 BLTU / 111 BGEU
    // 注意 010/011 在译码级已被判非法，此处的 default 仅作防护。
    always @(*) begin
        case (ex_br_f3)
            3'b000:  ex_br_cond =  ex_br_eq;
            3'b001:  ex_br_cond = !ex_br_eq;
            3'b100:  ex_br_cond =  ex_br_lt;
            3'b101:  ex_br_cond = !ex_br_lt;
            3'b110:  ex_br_cond =  ex_br_ltu;
            3'b111:  ex_br_cond = !ex_br_ltu;
            default: ex_br_cond = 1'b0;
        endcase
    end

    assign ex_taken  = dx_valid && (dx_ctrl[9] ? ex_br_cond : (dx_ctrl[10] | dx_ctrl[11]));
    assign ex_target = dx_ctrl[11] ? {ex_alu_y[31:1], 1'b0} : ex_alu_y;

    // ------------------------- 异常 / 中断 -------------------------
    assign ex_addr_lo  = ex_alu_y[1:0];
    assign ex_is_load  = dx_ctrl[7];
    assign ex_is_store = dx_ctrl[8];
    assign ex_is_csr   = dx_ctrl[26];

    assign ex_misalign = dx_valid &&
        ( (ex_is_load  && ((dx_instr[14:12] == 3'b001 && ex_addr_lo[0]) ||
                           (dx_instr[14:12] == 3'b010 && (ex_addr_lo != 2'b00)) ||
                           (dx_instr[14:12] == 3'b101 && ex_addr_lo[0]))) ||
          (ex_is_store && ((dx_instr[14:12] == 3'b001 && ex_addr_lo[0]) ||
                           (dx_instr[14:12] == 3'b010 && (ex_addr_lo != 2'b00)))) );

    assign ex_illegal_csr = dx_valid && ex_is_csr && !ex_csr_legal;

    assign ex_exc = dx_valid && (dx_ctrl[17] | dx_ctrl[18] | dx_ctrl[19] |
                                 ex_misalign | ex_illegal_csr);

    assign irq_timer_ack = irq_timer & mie_mtie_en;
    assign irq_ext_ack   = irq_ext   & mie_meie_en;
    assign irq_take      = dx_valid && mstatus_mie_en && (irq_timer_ack | irq_ext_ack);

    assign trap_cause = ex_exc ?
                        (dx_ctrl[17]    ? `CAUSE_ECALL_M :
                         dx_ctrl[18]    ? `CAUSE_BREAKPOINT :
                         dx_ctrl[19]    ? `CAUSE_ILLEGAL :
                         ex_illegal_csr ? `CAUSE_ILLEGAL :
                         ex_is_store    ? `CAUSE_STORE_MISALIGN : `CAUSE_LOAD_MISALIGN) :
                        (irq_timer_ack ? `CAUSE_IRQ_TIMER : `CAUSE_IRQ_EXT);

    assign trap_tval = ex_exc ?
                       (ex_misalign ? ex_alu_y :
                        ((dx_ctrl[19] | ex_illegal_csr) ? dx_instr : 32'd0)) :
                       32'd0;

    assign trap_take = dx_valid && (ex_exc || irq_take);

    assign ex_mret = dx_valid && dx_ctrl[16];

    assign flush       = trap_take | ex_taken | ex_mret;
    assign redirect_pc = trap_take ? {mtvec_i[31:2], 2'b00} :
                         ex_mret   ? {mepc_i[31:2], 2'b00} : ex_target;

    //========================================================================
    // CSR 写数据
    //========================================================================
    always @(*) begin
        case (dx_ctrl[22:21])
            `CSR_RS: ex_csr_wdata = ex_csr_rdata | (dx_ctrl[15] ? {27'd0, dx_instr[19:15]} : fwd_rs1);
            `CSR_RC: ex_csr_wdata = ex_csr_rdata & ~(dx_ctrl[15] ? {27'd0, dx_instr[19:15]} : fwd_rs1);
            default: ex_csr_wdata = dx_ctrl[15] ? {27'd0, dx_instr[19:15]} : fwd_rs1;
        endcase
        ex_csr_we = dx_valid && dx_ctrl[14] && !trap_take;
    end

    rv_csr u_csr (
        .clk         (clk),
        .rst_n       (rst_n),
        .csr_we      (ex_csr_we),
        .csr_addr    (dx_instr[31:20]),
        .csr_wdata   (ex_csr_wdata),
        .csr_rdata   (ex_csr_rdata),
        .csr_legal   (ex_csr_legal),
        .trap        (trap_take),
        .trap_pc     (dx_pc),
        .trap_cause  (trap_cause),
        .trap_tval   (trap_tval),
        .mret        (ex_mret),
        .instret_inc (wb_valid && wb_new),
        .irq_timer   (irq_timer),
        .irq_ext     (irq_ext),
        .mtvec_o     (mtvec_i),
        .mepc_o      (mepc_i),
        .mstatus_mie (mstatus_mie_en),
        .mie_mtie    (mie_mtie_en),
        .mie_meie    (mie_meie_en)
    );

    //========================================================================
    // EX/MEM
    //========================================================================
    assign me_rd_idx   = me_instr[11:7];
    assign me_is_load  = me_ctrl[7];
    assign me_is_store = me_ctrl[8];
    assign me_is_access = me_valid && (me_is_load | me_is_store);
    assign me_issue     = me_is_access && !me_started;

    assign dmem_addr  = me_result;
    assign dmem_req   = me_issue;
    assign dmem_we    = me_is_store;
    assign dmem_be    = me_be;
    assign dmem_wdata = me_wdata;

    always @(*) begin
        case (me_instr[14:12])
            3'b000:  me_be = 4'b0001 << me_result[1:0];
            3'b001:  me_be = 4'b0011 << me_result[1:0];
            3'b010:  me_be = 4'b1111;
            default: me_be = 4'b1111;
        endcase
    end

    always @(*) begin
        case (me_instr[14:12])
            3'b000:  me_wdata = {4{me_store_data[7:0]}};
            3'b001:  me_wdata = {2{me_store_data[15:0]}};
            default: me_wdata = me_store_data;
        endcase
    end

    //========================================================================
    // MEM/WB
    //========================================================================
    assign wb_rd_idx = wb_instr[11:7];
    assign wb_off    = wb_alu[1:0];
    assign wb_word   = wb_rdata >> {wb_off, 3'b000};

    // 访存写回扩展（按指令 funct3）：
    //   000=LB 001=LH 010=LW 100=LBU 101=LHU（011=LD 非法，已在译码级拦截）
    //   LB/LH 符号扩展；LBU/LHU 零扩展；LW 按 32 位原值写回
    always @(*) begin
        case (wb_instr[14:12])
            3'b000:  wb_load_ext = {{24{wb_word[7]}},  wb_word[7:0]};   // LB
            3'b001:  wb_load_ext = {{16{wb_word[15]}}, wb_word[15:0]};  // LH
            3'b010:  wb_load_ext = wb_word;                             // LW
            3'b100:  wb_load_ext = {24'd0, wb_word[7:0]};               // LBU
            3'b101:  wb_load_ext = {16'd0, wb_word[15:0]};              // LHU
            default: wb_load_ext = wb_word;
        endcase
    end

    always @(*) begin
        case (wb_ctrl[5:4])
            `WB_MEM: wb_value = wb_load_ext;
            `WB_PC4: wb_value = wb_pc + 32'd4;
            `WB_CSR: wb_value = wb_csr_rdata;
            default: wb_value = wb_alu;
        endcase
    end

    //========================================================================
    // 前递
    //========================================================================
    wire me_fwd_ok = me_valid && me_ctrl[6] && !me_ctrl[7] && (me_rd_idx != 5'd0);
    wire wb_fwd_ok = wb_valid && wb_ctrl[6] && (wb_rd_idx != 5'd0);

    wire me_hit1 = me_fwd_ok && (me_rd_idx == dx_rs1_idx);
    wire wb_hit1 = wb_fwd_ok && (wb_rd_idx == dx_rs1_idx);
    wire me_hit2 = me_fwd_ok && (me_rd_idx == dx_rs2_idx);
    wire wb_hit2 = wb_fwd_ok && (wb_rd_idx == dx_rs2_idx);

    assign fwd_rs1 = me_hit1 ? me_fwd_data : (wb_hit1 ? wb_value : dx_rs1);
    assign fwd_rs2 = me_hit2 ? me_fwd_data : (wb_hit2 ? wb_value : dx_rs2);

    //========================================================================
    // 冲突检测
    //========================================================================
    wire [6:0] id_opc = if_instr[6:0];
    wire id_use_rs1 = (id_opc == `OPC_REG)    || (id_opc == `OPC_IMM) ||
                      (id_opc == `OPC_LOAD)   || (id_opc == `OPC_STORE) ||
                      (id_opc == `OPC_BRANCH) || (id_opc == `OPC_JALR) ||
                      ((id_opc == `OPC_SYSTEM) && (if_instr[14] == 1'b0));
    wire id_use_rs2 = (id_opc == `OPC_REG) || (id_opc == `OPC_STORE) ||
                      (id_opc == `OPC_BRANCH);

    assign load_use = dx_valid && dx_ctrl[7] && (dx_rd_idx != 5'd0) &&
                      ((id_use_rs1 && (dec_rs1 == dx_rd_idx)) ||
                       (id_use_rs2 && (dec_rs2 == dx_rd_idx)));

    assign mem_wait = me_is_access && !me_done;
    assign ex_busy  = ex_is_divop && !ex_muldiv_done;

    // load-use 只在 ID/EX 插入气泡，前端冻结但后端继续推进，避免死锁
    assign stall_front = load_use | mem_wait | ex_busy;
    assign stall_me    = mem_wait | ex_busy;

    //========================================================================
    // IF / IF-ID
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            fetch_addr <= RESET_PC;
            f_pres     <= 1'b0;
            f_pres_pc  <= 32'd0;
            fb_cnt     <= 2'd0;
            fb_head    <= 1'b0;
            if_valid   <= 1'b0;
            if_pc      <= 32'd0;
            if_instr   <= 32'd0;
        end else if (flush) begin
            fetch_addr <= redirect_pc;
            f_pres     <= 1'b0;
            f_pres_pc  <= 32'd0;
            fb_cnt     <= 2'd0;
            fb_head    <= 1'b0;
            if_valid   <= 1'b0;
        end else begin
            // ---- 发出新取指地址 ----
            if (f_issue) begin
                fetch_addr <= fetch_addr + 32'd4;
                f_pres     <= 1'b1;
                f_pres_pc  <= fetch_addr;
            end else begin
                f_pres     <= 1'b0;
            end

            // ---- 在途数据入队（标签为发出时的地址） ----
            if (f_pres) begin
                fb_pc[fb_wr_idx]    <= f_pres_pc;
                fb_instr[fb_wr_idx] <= imem_rdata;
            end

            // ---- 队列计数 / 头指针 ----
            if (f_pres && !fb_pop)      fb_cnt <= fb_cnt + 2'd1;
            else if (!f_pres && fb_pop) fb_cnt <= fb_cnt - 2'd1;
            if (fb_pop) fb_head <= ~fb_head;

            // ---- 队头 -> IF/ID ----
            if (!stall_front) begin
                if (fb_cnt != 2'd0) begin
                    if_valid <= 1'b1;
                    if_pc    <= fb_pc[fb_head];
                    if_instr <= fb_instr[fb_head];
                end else begin
                    if_valid <= 1'b0;
                end
            end
        end
    end

    //========================================================================
    // ID -> EX
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            dx_valid       <= 1'b0;
            dx_pc          <= 32'd0;
            dx_instr       <= 32'd0;
            dx_ctrl        <= 32'd0;
            dx_imm         <= 32'd0;
            dx_rs1         <= 32'd0;
            dx_rs2         <= 32'd0;
            ex_div_start_q <= 1'b0;
        end else if (trap_take || ex_mret) begin
            // 异常 / mret：本条指令必须被清除（无论是否停顿）
            dx_valid       <= 1'b0;
            ex_div_start_q <= 1'b0;
        end else if (stall_me) begin
            // 后端停顿：dx 保持不动（不接纳新指令）
            // 注意：此时若 ex_taken，本条分支/JAL 仍留在 dx 里等待继续下传
            if (ex_is_divop) ex_div_start_q <= 1'b1;
        end else if (ex_taken) begin
            // 分支/JAL 已在本拍进入 EX/MEM，dx 必须变成气泡，
            // 否则其后的顺延指令会跟着执行
            dx_valid       <= 1'b0;
            ex_div_start_q <= 1'b0;
        end else if (load_use) begin
            dx_valid       <= 1'b0;      // 插入气泡，等 load 数据到达
            ex_div_start_q <= 1'b0;
        end else begin
            dx_valid       <= if_valid;
            dx_pc          <= if_pc;
            dx_instr       <= if_instr;
            dx_ctrl        <= dec_ctrl;
            dx_imm         <= dec_imm;
            dx_rs1         <= rf_rdata1;
            dx_rs2         <= rf_rdata2;
            ex_div_start_q <= 1'b0;
        end
    end

    //========================================================================
    // EX -> MEM
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            me_valid      <= 1'b0;
            me_pc         <= 32'd0;
            me_instr      <= 32'd0;
            me_ctrl       <= 32'd0;
            me_result     <= 32'd0;
            me_fwd_data   <= 32'd0;
            me_store_data <= 32'd0;
            me_csr_rdata  <= 32'd0;
            me_rdata      <= 32'd0;
            me_started    <= 1'b0;
            me_done       <= 1'b0;
        end else if (stall_me) begin
            if (me_issue) me_started <= 1'b1;
            if (me_is_access && dmem_ack && !me_done) begin
                me_rdata <= dmem_rdata;
                me_done  <= 1'b1;
            end
        end else begin
            me_valid      <= dx_valid && !trap_take && !ex_mret;
            me_pc         <= dx_pc;
            me_instr      <= dx_instr;
            me_ctrl       <= dx_ctrl;
            me_result     <= ex_result;
            me_fwd_data   <= ex_wb_value;
            me_store_data <= fwd_rs2;
            me_csr_rdata  <= ex_csr_rdata;
            me_started    <= 1'b0;
            me_done       <= 1'b0;
        end
    end

    //========================================================================
    // MEM -> WB
    //========================================================================
    always @(posedge clk or negedge rst_n) begin
        if (!rst_n) begin
            wb_valid     <= 1'b0;
            wb_new       <= 1'b0;
            wb_pc        <= 32'd0;
            wb_instr     <= 32'd0;
            wb_ctrl      <= 32'd0;
            wb_alu       <= 32'd0;
            wb_rdata     <= 32'd0;
            wb_csr_rdata <= 32'd0;
        end else if (stall_me) begin
            wb_new <= 1'b0;
        end else begin
            wb_valid     <= me_valid;
            wb_new       <= me_valid;
            wb_pc        <= me_pc;
            wb_instr     <= me_instr;
            wb_ctrl      <= me_ctrl;
            wb_alu       <= me_result;
            wb_rdata     <= me_rdata;
            wb_csr_rdata <= me_csr_rdata;
        end
    end

    //========================================================================
    // 寄存器堆
    //========================================================================
    assign wb_we = wb_valid && wb_new && wb_ctrl[6] && (wb_rd_idx != 5'd0);

    rv_regfile u_rf (
        .clk    (clk),
        .rst_n  (rst_n),
        .we     (wb_we),
        .waddr  (wb_rd_idx),
        .wdata  (wb_value),
        .raddr1 (dec_rs1),
        .rdata1 (rf_rdata1),
        .raddr2 (dec_rs2),
        .rdata2 (rf_rdata2)
    );

    //========================================================================
    // 提交轨迹
    //========================================================================
    assign commit_valid   = wb_valid && wb_new;
    assign commit_pc      = wb_pc;
    assign commit_instr   = wb_instr;
    assign commit_rd_we   = wb_valid && wb_new && wb_ctrl[6] && (wb_rd_idx != 5'd0);
    assign commit_rd      = wb_rd_idx;
    assign commit_rd_data = wb_value;

endmodule
