// rv32_core_sva: assertions bound into rv32_core (ARCHITECTURE.md 6.7).
//
// Active in every simulation that compiles dv/core/sva/rv32_bind.sv. They
// check the core's bus behaviour against B1 to B3 and the RVFI stream against
// its own invariants. The checks are written from the specification, not
// from the RTL: they count transactions and track the expected program
// counter themselves.

module rv32_core_sva
  import rv32_pkg::*;
#(
  parameter logic [31:0] RESET_PC = 32'h8000_0000
)(
  input logic        clk_i,
  input logic        rst_ni,

  input logic        instr_req_o,
  input logic        instr_gnt_i,
  input logic [31:0] instr_addr_o,
  input logic        instr_rvalid_i,

  input logic        data_req_o,
  input logic        data_gnt_i,
  input logic [31:0] data_addr_o,
  input logic        data_we_o,
  input logic [3:0]  data_be_o,
  input logic [31:0] data_wdata_o,
  input logic        data_rvalid_i,

  input logic        halted_o,

  // register file read ports, as seen by ID
  input logic [4:0]  rf_raddr_a,
  input logic [31:0] rf_rdata_a,
  input logic [4:0]  rf_raddr_b,
  input logic [31:0] rf_rdata_b
`ifdef RVFI
  , input rvfi_t     rvfi_o
`endif
);

  default clocking cb @(posedge clk_i); endclocking
  default disable iff (!rst_ni);

  // --------------------------------------------------------------------------
  // B1: once req is high, req and every request signal hold until gnt
  // --------------------------------------------------------------------------
  a_b1_instr: assert property (instr_req_o && !instr_gnt_i |=> instr_req_o && $stable(instr_addr_o))
    else $error("B1: instruction request changed before its grant");

  a_b1_data: assert property (
    data_req_o && !data_gnt_i
    |=> data_req_o && $stable({data_addr_o, data_we_o, data_be_o, data_wdata_o}))
    else $error("B1: data request changed before its grant");

  // --------------------------------------------------------------------------
  // B2 and B3, with a count of granted transactions still waiting for rvalid
  // --------------------------------------------------------------------------
  logic [1:0] instr_outst_q, data_outst_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      instr_outst_q <= '0;
      data_outst_q  <= '0;
    end else begin
      instr_outst_q <= instr_outst_q + {1'b0, instr_req_o && instr_gnt_i} - {1'b0, instr_rvalid_i};
      data_outst_q  <= data_outst_q  + {1'b0, data_req_o && data_gnt_i}   - {1'b0, data_rvalid_i};
    end
  end

  // B2: an rvalid answers a request granted in an earlier cycle
  a_b2_instr: assert property (instr_rvalid_i |-> instr_outst_q != 2'd0)
    else $error("B2: instruction rvalid without an outstanding grant");
  a_b2_data: assert property (data_rvalid_i |-> data_outst_q != 2'd0)
    else $error("B2: data rvalid without an outstanding grant");

  // B3: a request is raised only with nothing outstanding, or in the cycle of
  // the rvalid that completes the outstanding transaction
  a_b3_instr: assert property (instr_req_o |-> instr_outst_q == 2'd0 || instr_rvalid_i)
    else $error("B3: second instruction request while one is outstanding");
  a_b3_data: assert property (data_req_o |-> data_outst_q == 2'd0 || data_rvalid_i)
    else $error("B3: second data request while one is outstanding");

  // --------------------------------------------------------------------------
  // x0 always reads as zero
  // --------------------------------------------------------------------------
  a_x0_a: assert property (rf_raddr_a == 5'd0 |-> rf_rdata_a == '0)
    else $error("x0 read as nonzero (port a)");
  a_x0_b: assert property (rf_raddr_b == 5'd0 |-> rf_rdata_b == '0)
    else $error("x0 read as nonzero (port b)");

`ifdef RVFI
  // --------------------------------------------------------------------------
  // Retirement stream
  // --------------------------------------------------------------------------
  logic        retired_q;         // at least one instruction retired since reset
  logic [63:0] next_order_q;
  logic [31:0] next_pc_q;         // pc_wdata of the previous retirement

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      retired_q    <= 1'b0;
      next_order_q <= '0;
      next_pc_q    <= RESET_PC;
    end else if (rvfi_o.valid) begin
      retired_q    <= 1'b1;
      next_order_q <= rvfi_o.order + 64'd1;
      next_pc_q    <= rvfi_o.pc_wdata;
    end
  end

  // order increments by one, starting at 0
  a_rvfi_order: assert property (rvfi_o.valid |-> rvfi_o.order == next_order_q)
    else $error("RVFI order is %0d, expected %0d", rvfi_o.order, next_order_q);

  // pc_rdata equals the previous pc_wdata (and RESET_PC for the first one).
  // This is also the check that a flushed instruction never reaches WB: an
  // instruction from a flushed path does not start where the previous
  // retired instruction said execution continues.
  a_rvfi_pc: assert property (rvfi_o.valid |-> rvfi_o.pc_rdata == next_pc_q)
    else $error("RVFI pc_rdata %08x, expected %08x (wrong-path or lost instruction)",
                rvfi_o.pc_rdata, next_pc_q);

  // no retirement after halted_o
  a_no_retire_after_halt: assert property (halted_o |-> !rvfi_o.valid)
    else $error("instruction retired after halted_o");

  // rd_wdata is 0 when rd_addr is 0
  a_rvfi_rd_x0: assert property (rvfi_o.valid && rvfi_o.rd_addr == 5'd0 |-> rvfi_o.rd_wdata == '0)
    else $error("RVFI rd_wdata nonzero for rd = x0");

  // a trap writes no register and no memory
  a_rvfi_trap: assert property (
    rvfi_o.valid && rvfi_o.trap
    |-> rvfi_o.rd_addr == 5'd0 && rvfi_o.mem_wmask == 4'b0000 && rvfi_o.halt)
    else $error("trapping instruction has side effects or no halt flag");
`endif

endmodule
