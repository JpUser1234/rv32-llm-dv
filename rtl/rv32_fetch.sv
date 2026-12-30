// rv32_fetch: PC, instruction-port request logic and a 2-entry fall-through FIFO.
//
// Bus rules (ARCHITECTURE.md 5.3):
//   B1  once instr_req_o is high, it and instr_addr_o hold until instr_gnt_i
//   B2  every grant gets exactly one rvalid, in order, at least a cycle later
//   B3  at most one transaction outstanding; a new request may be raised in
//       the cycle whose rvalid completes the previous one
//
// Why two FIFO entries: a request is only issued when its response is sure to
// find a slot, counting the slots already promised to responses in flight.
// With one fetch in flight every cycle (zero-wait memory), a single slot would
// halve the fetch rate whenever ID stalls; two keep one fetch per cycle.
//
// Redirects (ARCHITECTURE.md 5.4): an issued fetch cannot be cancelled (B1,
// B2). If one is pending or outstanding when EX redirects, `kill_q` marks it
// and its response is dropped on arrival. A response that arrives in the
// redirect cycle itself is dropped directly. B3 guarantees that one bit is
// enough. The redirect target drives instr_addr_o combinationally whenever a
// new request can be raised in the redirect cycle.

module rv32_fetch #(
  parameter logic [31:0] RESET_PC = 32'h8000_0000
)(
  input  logic        clk_i,
  input  logic        rst_ni,

  // instruction port, read only
  output logic        instr_req_o,
  input  logic        instr_gnt_i,
  output logic [31:0] instr_addr_o,
  input  logic        instr_rvalid_i,
  input  logic [31:0] instr_rdata_i,

  // from EX
  input  logic        redirect_i,      // a taken branch or jump leaves EX
  input  logic [31:0] redirect_pc_i,
  input  logic        halt_i,          // a trap leaves EX: flush, then fetch nothing

  // to ID
  output logic        valid_o,
  output logic [31:0] pc_o,
  output logic [31:0] insn_o,
  input  logic        ready_i
);

  // Injected defect (ARCHITECTURE.md 6.8), selected at run time with +bug=N.
  logic bug_keep_killed;                 // 6: response in the redirect cycle not dropped
`ifdef BUG_INJECT
  int unsigned bug_q;
  initial begin
    if (!$value$plusargs("bug=%d", bug_q)) bug_q = 0;
  end
  assign bug_keep_killed = (bug_q == 6);
`else
  assign bug_keep_killed = 1'b0;
`endif

  logic flush;
  assign flush = redirect_i || halt_i;

  // --------------------------------------------------------------------------
  // Transaction state
  // --------------------------------------------------------------------------
  logic        run_q;        // low during the first cycle after reset: no request in reset
  logic        halt_q;       // a trap was taken; fetch nothing until reset
  logic [31:0] pc_q;         // address of the next new request
  logic        pend_q;       // request raised last cycle without a grant (B1: hold it)
  logic [31:0] pend_addr_q;  // its address
  logic        outst_q;      // a granted request waits for its rvalid
  logic [31:0] outst_pc_q;   // its address
  logic        kill_q;       // the request in flight belongs to a flushed path

  logic [1:0]  count_q;      // FIFO occupancy, 0 to 2
  logic [31:0] fifo_pc_q   [2];
  logic [31:0] fifo_insn_q [2];

  // --------------------------------------------------------------------------
  // Responses
  // --------------------------------------------------------------------------
  logic rsp_keep;

  assign rsp_keep = instr_rvalid_i && !kill_q && !(flush && !bug_keep_killed);

  // --------------------------------------------------------------------------
  // Requests
  // --------------------------------------------------------------------------
  logic        bus_free;     // B3: nothing outstanding, or it completes now
  logic        has_room;     // FIFO entries + responses in flight + this one <= 2
  logic        new_req;
  logic [31:0] new_addr;

  assign bus_free = !outst_q || instr_rvalid_i;
  assign has_room = flush                              // the FIFO empties this cycle
                 || (count_q == 2'd0)
                 || (count_q == 2'd1 && !outst_q);
  assign new_req  = run_q && !halt_q && !halt_i && !pend_q && bus_free && has_room;
  assign new_addr = redirect_i ? redirect_pc_i : pc_q;

  assign instr_req_o  = pend_q || new_req;
  assign instr_addr_o = pend_q ? pend_addr_q : new_addr;

  logic granted;
  assign granted = instr_req_o && instr_gnt_i;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni) begin
      run_q   <= 1'b0;
      halt_q  <= 1'b0;
      pc_q    <= RESET_PC;
      pend_q  <= 1'b0;
      outst_q <= 1'b0;
      kill_q  <= 1'b0;
    end else begin
      run_q   <= 1'b1;
      pend_q  <= instr_req_o && !instr_gnt_i;
      outst_q <= granted || (outst_q && !instr_rvalid_i);

      if (halt_i) halt_q <= 1'b1;

      if (new_req)         pc_q <= new_addr + 32'd4;
      else if (redirect_i) pc_q <= redirect_pc_i;     // fetched once the bus is free

      // The request in flight after this cycle, if any, is the pending one or
      // an outstanding one whose rvalid has not arrived. On a flush it fetches
      // a dead path; otherwise the mark clears when its rvalid arrives.
      if (flush)               kill_q <= pend_q || (outst_q && !instr_rvalid_i);
      else if (instr_rvalid_i) kill_q <= 1'b0;
    end
  end

  always_ff @(posedge clk_i) begin
    if (new_req && !instr_gnt_i) pend_addr_q <= new_addr;
    if (granted)                 outst_pc_q  <= instr_addr_o;
  end

  // --------------------------------------------------------------------------
  // FIFO. The output is the oldest entry, or the arriving response when the
  // FIFO is empty (fall-through).
  // --------------------------------------------------------------------------
  logic empty, take, pop, push, wr_idx;

  assign empty   = (count_q == 2'd0);
  assign valid_o = !halt_q && (!empty || rsp_keep);
  assign pc_o    = empty ? outst_pc_q    : fifo_pc_q[0];
  assign insn_o  = empty ? instr_rdata_i : fifo_insn_q[0];

  assign take   = valid_o && ready_i && !flush;   // ID takes the output
  assign pop    = take && !empty;                 // ... and it was a stored entry
  assign push   = rsp_keep && !(take && empty);   // store the response unless it fell through
  // Entries shift towards index 0 on a pop; a pushed entry goes behind the rest.
  assign wr_idx = flush ? 1'b0 : pop ? (count_q == 2'd2) : (count_q == 2'd1);

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)    count_q <= 2'd0;
    else if (flush) count_q <= {1'b0, push};
    else            count_q <= count_q + {1'b0, push} - {1'b0, pop};
  end

  always_ff @(posedge clk_i) begin
    if (pop) begin
      fifo_pc_q[0]   <= fifo_pc_q[1];
      fifo_insn_q[0] <= fifo_insn_q[1];
    end
    if (push) begin                      // written after the shift, so it wins
      fifo_pc_q[wr_idx]   <= outst_pc_q;
      fifo_insn_q[wr_idx] <= instr_rdata_i;
    end
  end

endmodule
