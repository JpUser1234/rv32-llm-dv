// Binds the assertions of dv/core/sva into the RTL. Compile this file with
// the design in every simulation; the RTL itself stays free of checks.

bind rv32_core rv32_core_sva #(
  .RESET_PC (RESET_PC)
) u_core_sva (
  .clk_i,
  .rst_ni,
  .instr_req_o,
  .instr_gnt_i,
  .instr_addr_o,
  .instr_rvalid_i,
  .data_req_o,
  .data_gnt_i,
  .data_addr_o,
  .data_we_o,
  .data_be_o,
  .data_wdata_o,
  .data_rvalid_i,
  .halted_o,
  .rf_raddr_a (id_rs1),
  .rf_rdata_a (id_rs1_val),
  .rf_raddr_b (id_rs2),
  .rf_rdata_b (id_rs2_val)
`ifdef RVFI
  , .rvfi_o
`endif
);

bind rv32_muldiv rv32_muldiv_sva u_muldiv_sva (
  .clk_i,
  .rst_ni,
  .req_valid_i,
  .req_ready_o,
  .rsp_valid_o,
  .rsp_ready_i,
  .result_o
);
