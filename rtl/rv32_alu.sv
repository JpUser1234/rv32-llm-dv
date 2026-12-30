// rv32_alu: integer ALU and branch comparator.
//
// For branches the decoder routes rs1 and rs2 to a_i and b_i, so the
// comparator reads the same (forwarded) operands as the arithmetic.

module rv32_alu
  import rv32_pkg::*;
(
  input  alu_op_e     op_i,
  input  logic [31:0] a_i,
  input  logic [31:0] b_i,
  output logic [31:0] result_o,

  input  logic [2:0]  br_funct3_i,
  output logic        br_taken_o
);

  // Injected defect (ARCHITECTURE.md 6.8), selected at run time with +bug=N.
  logic bug_bltu_signed;                        // 7: BLTU compares as signed
`ifdef BUG_INJECT
  int unsigned bug_q;
  initial begin
    if (!$value$plusargs("bug=%d", bug_q)) bug_q = 0;
  end
  assign bug_bltu_signed = (bug_q == 7);
`else
  assign bug_bltu_signed = 1'b0;
`endif

  always_comb begin
    unique case (op_i)
      ALU_ADD:  result_o = a_i + b_i;
      ALU_SUB:  result_o = a_i - b_i;
      ALU_SLL:  result_o = a_i << b_i[4:0];
      ALU_SLT:  result_o = {31'b0, $signed(a_i) < $signed(b_i)};
      ALU_SLTU: result_o = {31'b0, a_i < b_i};
      ALU_XOR:  result_o = a_i ^ b_i;
      ALU_SRL:  result_o = a_i >> b_i[4:0];
      ALU_SRA:  result_o = $unsigned($signed(a_i) >>> b_i[4:0]);
      ALU_OR:   result_o = a_i | b_i;
      ALU_AND:  result_o = a_i & b_i;
      default:  result_o = '0;                  // unused encodings
    endcase
  end

  logic eq, lt, ltu;

  assign eq  = (a_i == b_i);
  assign lt  = $signed(a_i) < $signed(b_i);
  assign ltu = a_i < b_i;

  always_comb begin
    unique case (br_funct3_i)
      F3_BEQ:  br_taken_o = eq;
      F3_BNE:  br_taken_o = !eq;
      F3_BLT:  br_taken_o = lt;
      F3_BGE:  br_taken_o = !lt;
      F3_BLTU: br_taken_o = bug_bltu_signed ? lt : ltu;
      F3_BGEU: br_taken_o = !ltu;
      default: br_taken_o = 1'b0;               // 010 and 011 decode as illegal
    endcase
  end

endmodule
