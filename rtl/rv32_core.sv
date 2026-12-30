// rv32_core: five-stage in-order RV32IM pipeline (ARCHITECTURE.md, section 5).
//
//   IF   rv32_fetch: PC, instruction-port requests, 2-entry fall-through FIFO
//   ID   decode, register read, immediate, illegal-instruction flag
//   EX   operand forwarding, ALU, branch resolution, M unit, D-port request
//   MEM  D-port response, load alignment and sign extension
//   WB   register write, RVFI record
//
// Flow control. Every pipeline register has a valid bit, and a stage moves on
// with a local handshake instead of a global stall:
//
//   stage_ready = !stage_valid || (stage_done && next_stage_ready)
//
// It reads: a stage can take a new instruction if it is empty, or if its
// current one finishes this cycle and the next stage takes it. stage_done is
// always 1 in ID and WB; EX waits for operands, the M unit and data_gnt_i;
// MEM waits for data_rvalid_i.
//
// Branches are predicted not taken and resolved in EX. The redirect flushes IF
// and ID, so a taken branch costs 2 cycles with zero-wait memory. Traps also
// resolve in EX, so an instruction in EX is never on a wrong path.

module rv32_core
  import rv32_pkg::*;
#(
  parameter logic [31:0] RESET_PC = 32'h8000_0000,
  parameter bit          FAST_MUL = 1'b1        // 0: iterative multiplier
)(
  input  logic        clk_i,
  input  logic        rst_ni,
  // instruction port, read only
  output logic        instr_req_o,
  input  logic        instr_gnt_i,
  output logic [31:0] instr_addr_o,
  input  logic        instr_rvalid_i,
  input  logic [31:0] instr_rdata_i,
  // data port
  output logic        data_req_o,
  input  logic        data_gnt_i,
  output logic [31:0] data_addr_o,              // word aligned
  output logic        data_we_o,
  output logic [3:0]  data_be_o,
  output logic [31:0] data_wdata_o,
  input  logic        data_rvalid_i,
  input  logic [31:0] data_rdata_i,
  output logic        halted_o
`ifdef RVFI
  , output rv32_pkg::rvfi_t rvfi_o
`endif
);

  // --------------------------------------------------------------------------
  // Injected defects (ARCHITECTURE.md 6.8), selected at run time with +bug=N.
  // Without BUG_INJECT every flag is a constant 0 and synthesis removes it.
  // --------------------------------------------------------------------------
  logic bug_no_wb_fwd_rs2;      //  1: no forwarding from WB to rs2
  logic bug_wb_over_mem;        //  2: WB wins over MEM when both match
  logic bug_fwd_x0;             //  3: results written to x0 are forwarded
  logic bug_no_store_data_wait; //  4: no load-use wait for a store's data operand
  logic bug_no_capture;         //  5: operands not captured while EX stalls
  logic bug_store_twice;        // 12: a store is issued twice when gnt is delayed
  logic bug_jalr_bit0;          // 13: JALR does not clear bit 0 of the target
`ifdef BUG_INJECT
  int unsigned bug_q;
  initial begin
    if (!$value$plusargs("bug=%d", bug_q)) bug_q = 0;
  end
  assign bug_no_wb_fwd_rs2      = (bug_q == 1);
  assign bug_wb_over_mem        = (bug_q == 2);
  assign bug_fwd_x0             = (bug_q == 3);
  assign bug_no_store_data_wait = (bug_q == 4);
  assign bug_no_capture         = (bug_q == 5);
  assign bug_store_twice        = (bug_q == 12);
  assign bug_jalr_bit0          = (bug_q == 13);
`else
  assign bug_no_wb_fwd_rs2      = 1'b0;
  assign bug_wb_over_mem        = 1'b0;
  assign bug_fwd_x0             = 1'b0;
  assign bug_no_store_data_wait = 1'b0;
  assign bug_no_capture         = 1'b0;
  assign bug_store_twice        = 1'b0;
  assign bug_jalr_bit0          = 1'b0;
`endif

  // --------------------------------------------------------------------------
  // Pipeline registers (declared up front: forwarding reads later stages)
  // --------------------------------------------------------------------------
  // IF/ID
  logic        id_valid_q;
  logic [31:0] id_pc_q, id_insn_q;
  // ID/EX
  logic        ex_valid_q;
  ctrl_t       ex_ctrl_q;
  logic [31:0] ex_pc_q, ex_imm_q, ex_rs1_val_q, ex_rs2_val_q;
  logic [4:0]  ex_rs1_q, ex_rs2_q, ex_rd_q;
  // EX/MEM
  logic        mem_valid_q;
  logic        mem_rd_we_q, mem_is_load_q, mem_is_store_q, mem_trap_q;
  logic [4:0]  mem_rd_q;
  logic [31:0] mem_result_q;
  logic [1:0]  mem_offset_q;
  logic [2:0]  mem_funct3_q;
  // MEM/WB
  logic        wb_valid_q;
  logic        wb_rd_we_q, wb_trap_q;
  logic [4:0]  wb_rd_q;
  logic [31:0] wb_wdata_q;
`ifdef RVFI
  logic [31:0] ex_insn_q;
  rvfi_info_t  ex_info, mem_info_q, wb_info_q;
`endif

  // Handshake signals
  logic id_ready, ex_ready, ex_done, ex_fire, mem_ready, mem_done;
  logic redirect, trap_fire, flush;
  logic [31:0] redirect_pc;

  // ==========================================================================
  // IF
  // ==========================================================================
  logic        if_valid;
  logic [31:0] if_pc, if_insn;

  rv32_fetch #(
    .RESET_PC (RESET_PC)
  ) u_fetch (
    .clk_i,
    .rst_ni,
    .instr_req_o,
    .instr_gnt_i,
    .instr_addr_o,
    .instr_rvalid_i,
    .instr_rdata_i,
    .redirect_i    (redirect),
    .redirect_pc_i (redirect_pc),
    .halt_i        (trap_fire),
    .valid_o       (if_valid),
    .pc_o          (if_pc),
    .insn_o        (if_insn),
    .ready_i       (id_ready)
  );

  // IF/ID register
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)       id_valid_q <= 1'b0;
    else if (flush)    id_valid_q <= 1'b0;
    else if (id_ready) id_valid_q <= if_valid;
  end

  always_ff @(posedge clk_i) begin
    if (id_ready && if_valid) begin
      id_pc_q   <= if_pc;
      id_insn_q <= if_insn;
    end
  end

  // ==========================================================================
  // ID
  // ==========================================================================
  ctrl_t       id_ctrl;
  logic [31:0] id_imm, id_rs1_val, id_rs2_val;
  logic [4:0]  id_rs1, id_rs2, id_rd;
  logic        wb_we;

  rv32_decode u_decode (
    .insn_i (id_insn_q),
    .ctrl_o (id_ctrl),
    .imm_o  (id_imm),
    .rs1_o  (id_rs1),
    .rs2_o  (id_rs2),
    .rd_o   (id_rd)
  );

  rv32_regfile u_regfile (
    .clk_i,
    .raddr_a_i (id_rs1),
    .rdata_a_o (id_rs1_val),
    .raddr_b_i (id_rs2),
    .rdata_b_o (id_rs2_val),
    .we_i      (wb_we),
    .waddr_i   (wb_rd_q),
    .wdata_i   (wb_wdata_q)
  );

  assign id_ready = !id_valid_q || ex_ready;      // ID is always done

  // ==========================================================================
  // EX: operands
  // ==========================================================================
  // Forwarding to EX: from MEM (non-load results only) and from WB. MEM is
  // younger, so it wins when both match. x0 is never forwarded.
  logic fwd_mem_rs1, fwd_wb_rs1, fwd_mem_rs2, fwd_wb_rs2;

  assign fwd_mem_rs1 = mem_valid_q && mem_rd_we_q && !mem_is_load_q
                    && mem_rd_q == ex_rs1_q && (ex_rs1_q != 5'd0 || bug_fwd_x0);
  assign fwd_wb_rs1  = wb_valid_q && wb_rd_we_q
                    && wb_rd_q == ex_rs1_q && (ex_rs1_q != 5'd0 || bug_fwd_x0);
  assign fwd_mem_rs2 = mem_valid_q && mem_rd_we_q && !mem_is_load_q
                    && mem_rd_q == ex_rs2_q && (ex_rs2_q != 5'd0 || bug_fwd_x0);
  assign fwd_wb_rs2  = wb_valid_q && wb_rd_we_q && !bug_no_wb_fwd_rs2
                    && wb_rd_q == ex_rs2_q && (ex_rs2_q != 5'd0 || bug_fwd_x0);

  function automatic logic [31:0] select_operand(
    input logic        from_mem,
    input logic        from_wb,
    input logic        wb_first,
    input logic [31:0] mem_value,
    input logic [31:0] wb_value,
    input logic [31:0] id_ex_value
  );
    if (from_mem && !(wb_first && from_wb)) return mem_value;
    if (from_wb)                            return wb_value;
    return id_ex_value;
  endfunction

  logic [31:0] rs1_fwd, rs2_fwd;

  assign rs1_fwd = select_operand(fwd_mem_rs1, fwd_wb_rs1, bug_wb_over_mem,
                                  mem_result_q, wb_wdata_q, ex_rs1_val_q);
  assign rs2_fwd = select_operand(fwd_mem_rs2, fwd_wb_rs2, bug_wb_over_mem,
                                  mem_result_q, wb_wdata_q, ex_rs2_val_q);

  // A load's result is ready only once the load reaches WB: its consumer
  // waits in EX while the load is in MEM (one bubble with zero-wait memory).
  logic load_use_rs1, load_use_rs2, operands_ready;

  assign load_use_rs1 = ex_ctrl_q.uses_rs1 && mem_valid_q && mem_is_load_q && mem_rd_we_q
                     && mem_rd_q == ex_rs1_q && ex_rs1_q != 5'd0;
  assign load_use_rs2 = ex_ctrl_q.uses_rs2 && mem_valid_q && mem_is_load_q && mem_rd_we_q
                     && mem_rd_q == ex_rs2_q && ex_rs2_q != 5'd0
                     && !(bug_no_store_data_wait && ex_ctrl_q.is_store);
  assign operands_ready = !load_use_rs1 && !load_use_rs2;

  // ==========================================================================
  // EX: ALU, branches, traps
  // ==========================================================================
  logic [31:0] alu_a, alu_b, alu_result;
  logic        br_cond;

  always_comb begin
    unique case (ex_ctrl_q.op_a)
      OPA_PC:   alu_a = ex_pc_q;
      OPA_ZERO: alu_a = '0;
      default:  alu_a = rs1_fwd;
    endcase
    unique case (ex_ctrl_q.op_b)
      OPB_IMM:  alu_b = ex_imm_q;
      OPB_FOUR: alu_b = 32'd4;
      default:  alu_b = rs2_fwd;
    endcase
  end

  rv32_alu u_alu (
    .op_i        (ex_ctrl_q.alu_op),
    .a_i         (alu_a),
    .b_i         (alu_b),
    .result_o    (alu_result),
    .br_funct3_i (ex_ctrl_q.funct3),
    .br_taken_o  (br_cond)
  );

  logic        taken, target_misaligned;
  logic [31:0] target;

  assign taken = ex_ctrl_q.is_jal || ex_ctrl_q.is_jalr || (ex_ctrl_q.is_branch && br_cond);

  always_comb begin
    target = (ex_ctrl_q.is_jalr ? rs1_fwd : ex_pc_q) + ex_imm_q;
    if (ex_ctrl_q.is_jalr && !bug_jalr_bit0) target[0] = 1'b0;
  end

  assign target_misaligned = (target[1:0] != 2'b00);   // IALIGN = 32

  // Memory request side: address is rs1 + imm, computed by the ALU
  logic [31:0] lsu_addr, lsu_wdata, mem_load_data;
  logic [3:0]  lsu_be;
  logic        lsu_misaligned;

  rv32_lsu u_lsu (
    .addr_i       (alu_result),
    .size_i       (ex_ctrl_q.funct3[1:0]),
    .store_data_i (rs2_fwd),
    .bus_addr_o   (lsu_addr),
    .be_o         (lsu_be),
    .wdata_o      (lsu_wdata),
    .misaligned_o (lsu_misaligned),
    .rdata_i      (data_rdata_i),
    .rsp_offset_i (mem_offset_q),
    .rsp_funct3_i (mem_funct3_q),
    .load_data_o  (mem_load_data)
  );

  logic ex_is_mem, ex_trap;

  assign ex_is_mem = ex_ctrl_q.is_load || ex_ctrl_q.is_store;
  assign ex_trap   = ex_ctrl_q.illegal || ex_ctrl_q.ecall || ex_ctrl_q.ebreak
                  || (taken && target_misaligned)
                  || (ex_is_mem && lsu_misaligned);

  // ==========================================================================
  // EX: M unit
  // ==========================================================================
  logic        md_req_valid, md_req_ready, md_rsp_valid, md_rsp_ready, md_issued_q;
  logic [31:0] md_result;

  assign md_req_valid = ex_valid_q && ex_ctrl_q.is_muldiv && operands_ready && !md_issued_q;
  assign md_rsp_ready = ex_valid_q && ex_ctrl_q.is_muldiv && mem_ready;

  rv32_muldiv #(
    .FAST_MUL (FAST_MUL)
  ) u_muldiv (
    .clk_i,
    .rst_ni,
    .req_valid_i (md_req_valid),
    .req_ready_o (md_req_ready),
    .op_i        (ex_ctrl_q.funct3),
    .a_i         (rs1_fwd),
    .b_i         (rs2_fwd),
    .rsp_valid_o (md_rsp_valid),
    .rsp_ready_i (md_rsp_ready),
    .result_o    (md_result)
  );

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                           md_issued_q <= 1'b0;
    else if (ex_fire)                      md_issued_q <= 1'b0;
    else if (md_req_valid && md_req_ready) md_issued_q <= 1'b1;
  end

  // ==========================================================================
  // EX: D-port request phase
  // ==========================================================================
  // Raised only when operands are ready, MEM can take the instruction and the
  // access is aligned. None of these can change until the grant: EX stalls,
  // so MEM only drains and the operands are held by operand capture (B1).
  // Write data comes from rs2, which only a store reads: a load drives zero,
  // so its request signals stay stable too (docs/bugs/003).
  //
  // Injected defect 12 replays a store whose grant was delayed: it stays in
  // EX after the first grant, waits for that write's rvalid (B3), and issues
  // the same write again.
  logic data_req, store_replay;
  logic req_waited_q, replayed_q, replay_wait_q;

  assign data_req = ex_valid_q && ex_is_mem && !ex_trap && operands_ready && mem_ready
                 && (!replay_wait_q || data_rvalid_i);
  assign store_replay = bug_store_twice && ex_ctrl_q.is_store && req_waited_q && !replayed_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      req_waited_q  <= 1'b0;
      replayed_q    <= 1'b0;
      replay_wait_q <= 1'b0;
    end else if (ex_fire) begin
      req_waited_q  <= 1'b0;
      replayed_q    <= 1'b0;
      replay_wait_q <= 1'b0;
    end else begin
      if (data_req && !data_gnt_i) req_waited_q <= 1'b1;
      if (data_req && data_gnt_i && store_replay) begin
        replayed_q    <= 1'b1;
        replay_wait_q <= 1'b1;
      end else if (data_rvalid_i) begin
        replay_wait_q <= 1'b0;
      end
    end
  end

  assign data_req_o   = data_req;
  assign data_addr_o  = lsu_addr;
  assign data_we_o    = ex_ctrl_q.is_store;
  assign data_be_o    = lsu_be;
  assign data_wdata_o = ex_ctrl_q.is_store ? lsu_wdata : 32'd0;

  // ==========================================================================
  // EX: completion, redirect, trap
  // ==========================================================================
  always_comb begin
    if (!operands_ready)          ex_done = 1'b0;
    else if (ex_trap)             ex_done = 1'b1;
    else if (ex_is_mem)           ex_done = data_req && data_gnt_i && !store_replay;
    else if (ex_ctrl_q.is_muldiv) ex_done = md_rsp_valid;
    else                          ex_done = 1'b1;
  end

  assign ex_fire  = ex_valid_q && ex_done && mem_ready;
  assign ex_ready = !ex_valid_q || (ex_done && mem_ready);

  // A redirect fires once, in the cycle the branch leaves EX. Written out
  // instead of using ex_fire: a branch or trap never waits for data_gnt_i,
  // so the instruction port does not depend on the data port's grant.
  assign redirect    = ex_valid_q && taken && !ex_trap && operands_ready && mem_ready;
  assign redirect_pc = target;
  assign trap_fire   = ex_valid_q && ex_trap && operands_ready && mem_ready;
  assign flush       = redirect || trap_fire;

  logic [31:0] ex_result;
  assign ex_result = ex_ctrl_q.is_muldiv ? md_result : alu_result;

  // ID/EX register. While EX stalls, the forwarded operands are written back
  // ("operand capture"): a producer in WB leaves next cycle, and its value
  // would otherwise be lost.
  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)       ex_valid_q <= 1'b0;
    else if (flush)    ex_valid_q <= 1'b0;
    else if (ex_ready) ex_valid_q <= id_valid_q;
  end

  always_ff @(posedge clk_i) begin
    if (ex_ready) begin
      if (id_valid_q) begin
        ex_ctrl_q    <= id_ctrl;
        ex_pc_q      <= id_pc_q;
        ex_imm_q     <= id_imm;
        ex_rs1_q     <= id_rs1;
        ex_rs2_q     <= id_rs2;
        ex_rd_q      <= id_rd;
        ex_rs1_val_q <= id_rs1_val;
        ex_rs2_val_q <= id_rs2_val;
`ifdef RVFI
        ex_insn_q    <= id_insn_q;
`endif
      end
    end else if (!bug_no_capture) begin
      ex_rs1_val_q <= rs1_fwd;
      ex_rs2_val_q <= rs2_fwd;
    end
  end

`ifdef RVFI
  always_comb begin
    ex_info           = '0;
    ex_info.insn      = ex_insn_q;
    ex_info.rs1_addr  = ex_ctrl_q.uses_rs1 ? ex_rs1_q : 5'd0;
    ex_info.rs2_addr  = ex_ctrl_q.uses_rs2 ? ex_rs2_q : 5'd0;
    ex_info.rs1_rdata = ex_ctrl_q.uses_rs1 ? rs1_fwd  : '0;
    ex_info.rs2_rdata = ex_ctrl_q.uses_rs2 ? rs2_fwd  : '0;
    ex_info.pc_rdata  = ex_pc_q;
    ex_info.pc_wdata  = taken ? target : ex_pc_q + 32'd4;
    if (ex_is_mem && !ex_trap) begin
      ex_info.mem_addr  = lsu_addr;
      ex_info.mem_rmask = ex_ctrl_q.is_load  ? lsu_be    : 4'b0000;
      ex_info.mem_wmask = ex_ctrl_q.is_store ? lsu_be    : 4'b0000;
      ex_info.mem_wdata = ex_ctrl_q.is_store ? lsu_wdata : '0;
    end
  end
`endif

  // ==========================================================================
  // MEM: D-port response phase
  // ==========================================================================
  logic mem_access;

  assign mem_access = mem_valid_q && (mem_is_load_q || mem_is_store_q);
  assign mem_done   = !mem_access || data_rvalid_i;
  assign mem_ready  = !mem_valid_q || mem_done;   // WB is always ready

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)        mem_valid_q <= 1'b0;
    else if (mem_ready) mem_valid_q <= ex_fire;
  end

  always_ff @(posedge clk_i) begin
    if (ex_fire) begin
      mem_rd_q       <= ex_rd_q;
      mem_rd_we_q    <= ex_ctrl_q.rd_we && !ex_trap;
      mem_is_load_q  <= ex_ctrl_q.is_load && !ex_trap;
      mem_is_store_q <= ex_ctrl_q.is_store && !ex_trap;
      mem_trap_q     <= ex_trap;
      mem_result_q   <= ex_result;
      mem_offset_q   <= alu_result[1:0];
      mem_funct3_q   <= ex_ctrl_q.funct3;
`ifdef RVFI
      mem_info_q     <= ex_info;
`endif
    end
  end

  // ==========================================================================
  // WB
  // ==========================================================================
  logic mem_leaves;
  assign mem_leaves = mem_valid_q && mem_done;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) wb_valid_q <= 1'b0;
    else         wb_valid_q <= mem_leaves;
  end

  always_ff @(posedge clk_i) begin
    if (mem_leaves) begin
      wb_rd_q    <= mem_rd_q;
      wb_rd_we_q <= mem_rd_we_q;
      wb_trap_q  <= mem_trap_q;
      wb_wdata_q <= mem_is_load_q ? mem_load_data : mem_result_q;
`ifdef RVFI
      wb_info_q           <= mem_info_q;
      wb_info_q.mem_rdata <= mem_is_load_q ? data_rdata_i : '0;
`endif
    end
  end

  assign wb_we = wb_valid_q && wb_rd_we_q;

  // A trap retires as the last instruction; the core then stays halted.
  logic halted_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                      halted_q <= 1'b0;
    else if (wb_valid_q && wb_trap_q) halted_q <= 1'b1;
  end

  assign halted_o = halted_q;

`ifdef RVFI
  rv32_rvfi u_rvfi (
    .clk_i,
    .rst_ni,
    .valid_i    (wb_valid_q),
    .trap_i     (wb_trap_q),
    .rd_we_i    (wb_rd_we_q),
    .rd_addr_i  (wb_rd_q),
    .rd_wdata_i (wb_wdata_q),
    .info_i     (wb_info_q),
    .rvfi_o
  );
`endif

endmodule
