// rv32_muldiv: M extension unit with valid/ready handshakes (ARCHITECTURE.md 5.5).
//
//   FAST_MUL = 1  multiply: one 33x33 signed product, registered (1 cycle)
//   FAST_MUL = 0  multiply: radix-2 shift-and-add on magnitudes (32 cycles)
//   divide        radix-2 restoring on magnitudes, one quotient bit per cycle
//
// Division by zero returns all ones (quotient) or the dividend (remainder).
// INT_MIN / -1 returns INT_MIN with remainder 0. Neither traps.
// result_o stays stable while rsp_valid_o && !rsp_ready_i.

module rv32_muldiv
  import rv32_pkg::*;
#(
  parameter bit FAST_MUL = 1'b1
)(
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        req_valid_i,
  output logic        req_ready_o,
  input  logic [2:0]  op_i,                    // funct3
  input  logic [31:0] a_i,
  input  logic [31:0] b_i,

  output logic        rsp_valid_o,
  input  logic        rsp_ready_i,
  output logic [31:0] result_o
);

  // Injected defects (ARCHITECTURE.md 6.8), selected at run time with +bug=N.
  logic bug_rem_unsigned;                      // 10: REM ignores the dividend's sign
  logic bug_ovf_zero;                          // 11: INT_MIN / -1 returns 0
`ifdef BUG_INJECT
  int unsigned bug_q;
  initial begin
    if (!$value$plusargs("bug=%d", bug_q)) bug_q = 0;
  end
  assign bug_rem_unsigned = (bug_q == 10);
  assign bug_ovf_zero     = (bug_q == 11);
`else
  assign bug_rem_unsigned = 1'b0;
  assign bug_ovf_zero     = 1'b0;
`endif

  typedef enum logic [1:0] {
    S_IDLE,     // ready for a request
    S_BUSY,     // iterating
    S_DONE      // result_q valid, waiting for rsp_ready_i
  } state_e;

  state_e      state_q;
  logic [4:0]  count_q;      // iterations left after the current one
  logic [2:0]  op_q;
  logic [31:0] hi_q;         // mul: upper product half / div: partial remainder
  logic [31:0] lo_q;         // mul: multiplier, then lower half / div: dividend, then quotient
  logic [31:0] b_q;          // mul: multiplicand magnitude / div: divisor magnitude
  logic        neg_q;        // mul: negate product / div: negate quotient
  logic        rem_neg_q;    // div: negate remainder (the dividend was negative)
  logic        div_zero_q;   // div: divisor was zero
  logic        ovf_q;        // div: INT_MIN / -1 (only read by injected defect 11)
  logic [31:0] result_q;

  // --------------------------------------------------------------------------
  // Request decode: which operands are signed, and their magnitudes.
  // |INT_MIN| = 2^31 still fits in 32 unsigned bits.
  // --------------------------------------------------------------------------
  logic req_fire, is_div, a_signed, b_signed, a_neg, b_neg;
  logic [31:0] a_mag, b_mag;

  assign req_fire = req_valid_i && req_ready_o;
  assign is_div   = op_i[2];

  always_comb begin
    unique case (op_i)
      F3_MULH, F3_DIV, F3_REM:           {a_signed, b_signed} = 2'b11;
      F3_MULHSU:                         {a_signed, b_signed} = 2'b10;
      F3_MUL, F3_MULHU, F3_DIVU, F3_REMU: {a_signed, b_signed} = 2'b00;
      default:                           {a_signed, b_signed} = 2'b00;
    endcase
  end

  assign a_neg = a_signed && a_i[31];
  assign b_neg = b_signed && b_i[31];
  assign a_mag = a_neg ? -a_i : a_i;
  assign b_mag = b_neg ? -b_i : b_i;

  // --------------------------------------------------------------------------
  // Fast multiplier: sign- or zero-extend both operands to 33 bits, then to
  // 64. The low 64 bits of the product of two sign-extended numbers are the
  // same whether the multiply is signed or not, so one unsigned multiplier
  // serves MUL, MULH, MULHSU and MULHU.
  // --------------------------------------------------------------------------
  logic [32:0] a33, b33;
  logic [63:0] fast_prod;
  logic [31:0] fast_result;

  assign a33         = {a_signed && a_i[31], a_i};
  assign b33         = {b_signed && b_i[31], b_i};
  assign fast_prod   = {{31{a33[32]}}, a33} * {{31{b33[32]}}, b33};
  assign fast_result = (op_i == F3_MUL) ? fast_prod[31:0] : fast_prod[63:32];

  // --------------------------------------------------------------------------
  // One iteration step
  // --------------------------------------------------------------------------
  // Multiply: {hi, lo} holds the partial product in its upper bits and the
  // multiplier bits not yet used in its lower bits. Add the multiplicand to
  // hi when the next multiplier bit is 1, then shift everything right by one.
  // After 32 steps {hi, lo} is the 64-bit product of the magnitudes.
  logic [32:0] mul_sum;
  logic [31:0] mul_hi_d, mul_lo_d;

  assign mul_sum  = {1'b0, hi_q} + (lo_q[0] ? {1'b0, b_q} : 33'd0);
  assign mul_hi_d = mul_sum[32:1];
  assign mul_lo_d = {mul_sum[0], lo_q[31:1]};

  // Divide: shift the next dividend bit into the partial remainder r and try
  // to subtract the divisor d. Because r < d before the shift, the shifted
  // value is at most 2d - 1, so a successful subtraction leaves less than d
  // (< 2^32) and bit 32 of the 33-bit difference is 0; a failed one wraps
  // and sets bit 32. Bit 32 is therefore the borrow: no borrow means the
  // quotient bit is 1 and the difference is the new remainder, a borrow
  // restores the shifted value. With d = 0 every step succeeds, giving an
  // all-ones quotient and r = dividend, as the ISA requires for DIVU/REMU.
  logic [32:0] rem_shift;
  logic [32:0] div_diff;
  logic        q_bit;
  logic [31:0] div_hi_d, div_lo_d;

  assign rem_shift = {hi_q, lo_q[31]};
  assign div_diff  = rem_shift - {1'b0, b_q};
  assign q_bit     = !div_diff[32];
  assign div_hi_d  = q_bit ? div_diff[31:0] : rem_shift[31:0];
  assign div_lo_d  = {lo_q[30:0], q_bit};

  logic [31:0] hi_d, lo_d;

  assign hi_d = op_q[2] ? div_hi_d : mul_hi_d;
  assign lo_d = op_q[2] ? div_lo_d : mul_lo_d;

  // --------------------------------------------------------------------------
  // Final result, from the values after the last step
  // --------------------------------------------------------------------------
  logic [63:0] mag_prod, prod;
  logic [31:0] quotient, remainder, final_result;

  assign mag_prod  = {hi_d, lo_d};
  assign prod      = neg_q ? -mag_prod : mag_prod;
  assign quotient  = div_zero_q ? '1 :
                     (bug_ovf_zero && ovf_q) ? '0 :
                     neg_q ? -lo_d : lo_d;
  assign remainder = (rem_neg_q && !bug_rem_unsigned) ? -hi_d : hi_d;

  always_comb begin
    unique case (op_q)
      F3_MUL:           final_result = prod[31:0];
      F3_DIV, F3_DIVU:  final_result = quotient;
      F3_REM, F3_REMU:  final_result = remainder;
      default:          final_result = prod[63:32];   // MULH, MULHSU, MULHU
    endcase
  end

  // --------------------------------------------------------------------------
  // State
  // --------------------------------------------------------------------------
  assign req_ready_o = (state_q == S_IDLE);
  assign rsp_valid_o = (state_q == S_DONE);
  assign result_o    = result_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      state_q <= S_IDLE;
    end else begin
      unique case (state_q)
        S_IDLE: if (req_fire)                  state_q <= (FAST_MUL && !is_div) ? S_DONE : S_BUSY;
        S_BUSY: if (count_q == 5'd0)           state_q <= S_DONE;
        S_DONE: if (rsp_ready_i)               state_q <= S_IDLE;
        default:                               state_q <= S_IDLE;
      endcase
    end
  end

  always_ff @(posedge clk_i) begin
    if (req_fire) begin
      op_q       <= op_i;
      count_q    <= 5'd31;
      hi_q       <= '0;
      // mul: lo = multiplier, b = multiplicand; div: lo = dividend, b = divisor
      lo_q       <= is_div ? a_mag : b_mag;
      b_q        <= is_div ? b_mag : a_mag;
      neg_q      <= a_neg ^ b_neg;
      rem_neg_q  <= a_neg;
      div_zero_q <= is_div && (b_i == '0);
      ovf_q      <= (op_i == F3_DIV) && (a_i == 32'h8000_0000) && (b_i == '1);
      if (FAST_MUL && !is_div) result_q <= fast_result;
    end else if (state_q == S_BUSY) begin
      hi_q    <= hi_d;
      lo_q    <= lo_d;
      count_q <= count_q - 5'd1;
      if (count_q == 5'd0) result_q <= final_result;
    end
  end

endmodule
