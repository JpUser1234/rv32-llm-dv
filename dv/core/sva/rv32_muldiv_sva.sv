// rv32_muldiv_sva: handshake assertions bound into rv32_muldiv (ARCHITECTURE.md 6.7).

module rv32_muldiv_sva (
  input logic        clk_i,
  input logic        rst_ni,
  input logic        req_valid_i,
  input logic        req_ready_o,
  input logic        rsp_valid_o,
  input logic        rsp_ready_i,
  input logic [31:0] result_o
);

  default clocking cb @(posedge clk_i); endclocking
  default disable iff (!rst_ni);

  // The result holds under backpressure
  a_rsp_hold: assert property (rsp_valid_o && !rsp_ready_i |=> rsp_valid_o && $stable(result_o))
    else $error("M unit result changed under backpressure");

  // One operation at a time: after accepting a request, the unit accepts no
  // other until its response has been taken.
  logic busy_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)                          busy_q <= 1'b0;
    else if (req_valid_i && req_ready_o)  busy_q <= 1'b1;
    else if (rsp_valid_o && rsp_ready_i)  busy_q <= 1'b0;
  end

  a_one_at_a_time: assert property (busy_q |-> !req_ready_o)
    else $error("M unit ready for a request while one is in progress");

  a_rsp_only_when_busy: assert property (rsp_valid_o |-> busy_q)
    else $error("M unit response without a request");

endmodule
