// rv32_regfile: 31 x 32-bit registers, two read ports, one write port.
//
// x0 is hardwired to zero and has no storage. Reads are write-first: a read
// of the register being written in the same cycle returns the new value, so
// an instruction in ID sees the result that WB is writing (ARCHITECTURE.md 5.4).
// The registers have no reset; software initialises them (crt0, riscv_test.h).

module rv32_regfile (
  input  logic        clk_i,

  input  logic [4:0]  raddr_a_i,
  output logic [31:0] rdata_a_o,
  input  logic [4:0]  raddr_b_i,
  output logic [31:0] rdata_b_o,

  input  logic        we_i,
  input  logic [4:0]  waddr_i,
  input  logic [31:0] wdata_i
);

  logic [31:0] regs_q [31:1];

  always_ff @(posedge clk_i) begin
    if (we_i && waddr_i != 5'd0) regs_q[waddr_i] <= wdata_i;
  end

  always_comb begin
    if (raddr_a_i == 5'd0)                       rdata_a_o = '0;
    else if (we_i && waddr_i == raddr_a_i)       rdata_a_o = wdata_i;
    else                                         rdata_a_o = regs_q[raddr_a_i];

    if (raddr_b_i == 5'd0)                       rdata_b_o = '0;
    else if (we_i && waddr_i == raddr_b_i)       rdata_b_o = wdata_i;
    else                                         rdata_b_o = regs_q[raddr_b_i];
  end

endmodule
