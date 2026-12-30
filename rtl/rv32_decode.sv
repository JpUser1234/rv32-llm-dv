// rv32_decode: combinational RV32IM decoder with illegal-instruction detection.
//
// Decoding is strict: every encoding that RV32IM does not define is illegal,
// including all CSR instructions, FENCE.I, MRET and WFI (ARCHITECTURE.md 5.6).
// FENCE is accepted and executes as a no-op.

module rv32_decode
  import rv32_pkg::*;
(
  input  logic [31:0] insn_i,
  output ctrl_t       ctrl_o,
  output logic [31:0] imm_o,
  output logic [4:0]  rs1_o,
  output logic [4:0]  rs2_o,
  output logic [4:0]  rd_o
);

  logic [6:0] opcode;
  logic [2:0] funct3;
  logic [6:0] funct7;

  assign opcode = insn_i[6:0];
  assign funct3 = insn_i[14:12];
  assign funct7 = insn_i[31:25];
  assign rs1_o  = insn_i[19:15];
  assign rs2_o  = insn_i[24:20];
  assign rd_o   = insn_i[11:7];

  // Immediate formats (unprivileged spec, figure 2.4). Bit 31 is always the
  // sign bit, which keeps the sign extension off the decode path.
  logic [31:0] imm_i, imm_s, imm_b, imm_u, imm_j;

  assign imm_i = {{21{insn_i[31]}}, insn_i[30:20]};
  assign imm_s = {{21{insn_i[31]}}, insn_i[30:25], insn_i[11:7]};
  assign imm_b = {{20{insn_i[31]}}, insn_i[7], insn_i[30:25], insn_i[11:8], 1'b0};
  assign imm_u = {insn_i[31:12], 12'b0};
  assign imm_j = {{12{insn_i[31]}}, insn_i[19:12], insn_i[20], insn_i[30:21], 1'b0};

  ctrl_t ctrl;
  logic  illegal;

  always_comb begin
    ctrl        = '0;
    ctrl.op_a   = OPA_RS1;
    ctrl.op_b   = OPB_IMM;
    ctrl.alu_op = ALU_ADD;
    ctrl.funct3 = funct3;
    imm_o       = imm_i;
    illegal     = 1'b0;

    unique case (opcode)
      OPC_LUI: begin                              // rd = imm
        ctrl.rd_we = 1'b1;
        ctrl.op_a  = OPA_ZERO;
        imm_o      = imm_u;
      end

      OPC_AUIPC: begin                            // rd = pc + imm
        ctrl.rd_we = 1'b1;
        ctrl.op_a  = OPA_PC;
        imm_o      = imm_u;
      end

      OPC_JAL: begin                              // rd = pc + 4
        ctrl.rd_we  = 1'b1;
        ctrl.is_jal = 1'b1;
        ctrl.op_a   = OPA_PC;
        ctrl.op_b   = OPB_FOUR;
        imm_o       = imm_j;
      end

      OPC_JALR: begin                             // rd = pc + 4
        ctrl.rd_we    = 1'b1;
        ctrl.is_jalr  = 1'b1;
        ctrl.uses_rs1 = 1'b1;
        ctrl.op_a     = OPA_PC;
        ctrl.op_b     = OPB_FOUR;
        illegal       = (funct3 != 3'b000);
      end

      OPC_BRANCH: begin                           // the ALU inputs feed the comparator
        ctrl.is_branch = 1'b1;
        ctrl.uses_rs1  = 1'b1;
        ctrl.uses_rs2  = 1'b1;
        ctrl.op_b      = OPB_RS2;
        imm_o          = imm_b;
        illegal        = (funct3 == 3'b010) || (funct3 == 3'b011);
      end

      OPC_LOAD: begin                             // address = rs1 + imm
        ctrl.rd_we    = 1'b1;
        ctrl.is_load  = 1'b1;
        ctrl.uses_rs1 = 1'b1;
        illegal       = (funct3 == 3'b011) || (funct3 == 3'b110) || (funct3 == 3'b111);
      end

      OPC_STORE: begin                            // address = rs1 + imm, data = rs2
        ctrl.is_store = 1'b1;
        ctrl.uses_rs1 = 1'b1;
        ctrl.uses_rs2 = 1'b1;
        imm_o         = imm_s;
        illegal       = funct3[2] || (funct3[1:0] == 2'b11);
      end

      OPC_OP_IMM: begin
        ctrl.rd_we    = 1'b1;
        ctrl.uses_rs1 = 1'b1;
        unique case (funct3)
          3'b000: ctrl.alu_op = ALU_ADD;
          3'b010: ctrl.alu_op = ALU_SLT;
          3'b011: ctrl.alu_op = ALU_SLTU;
          3'b100: ctrl.alu_op = ALU_XOR;
          3'b110: ctrl.alu_op = ALU_OR;
          3'b111: ctrl.alu_op = ALU_AND;
          3'b001: begin                           // SLLI: shamt[5] must be 0 on RV32
            ctrl.alu_op = ALU_SLL;
            illegal     = (funct7 != F7_BASE);
          end
          default: begin                          // 3'b101: SRLI or SRAI
            ctrl.alu_op = (funct7 == F7_ALT) ? ALU_SRA : ALU_SRL;
            illegal     = (funct7 != F7_BASE) && (funct7 != F7_ALT);
          end
        endcase
      end

      OPC_OP: begin
        ctrl.rd_we    = 1'b1;
        ctrl.uses_rs1 = 1'b1;
        ctrl.uses_rs2 = 1'b1;
        ctrl.op_b     = OPB_RS2;
        if (funct7 == F7_MULDIV) begin
          ctrl.is_muldiv = 1'b1;
        end else if (funct7 == F7_BASE) begin
          unique case (funct3)
            3'b000:  ctrl.alu_op = ALU_ADD;
            3'b001:  ctrl.alu_op = ALU_SLL;
            3'b010:  ctrl.alu_op = ALU_SLT;
            3'b011:  ctrl.alu_op = ALU_SLTU;
            3'b100:  ctrl.alu_op = ALU_XOR;
            3'b101:  ctrl.alu_op = ALU_SRL;
            3'b110:  ctrl.alu_op = ALU_OR;
            default: ctrl.alu_op = ALU_AND;       // 3'b111
          endcase
        end else if (funct7 == F7_ALT && funct3 == 3'b000) begin
          ctrl.alu_op = ALU_SUB;
        end else if (funct7 == F7_ALT && funct3 == 3'b101) begin
          ctrl.alu_op = ALU_SRA;
        end else begin
          illegal = 1'b1;
        end
      end

      OPC_MISC_MEM: begin                         // FENCE (any fm/pred/succ) is a no-op
        illegal = (funct3 != 3'b000);             // FENCE.I is Zifencei: not RV32IM
      end

      OPC_SYSTEM: begin
        ctrl.ecall  = (insn_i == INSN_ECALL);
        ctrl.ebreak = (insn_i == INSN_EBREAK);
        illegal     = !ctrl.ecall && !ctrl.ebreak;
      end

      default: illegal = 1'b1;                    // includes every compressed encoding
    endcase

    if (illegal) begin
      ctrl         = '0;
      ctrl.illegal = 1'b1;
    end
  end

  assign ctrl_o = ctrl;

endmodule
