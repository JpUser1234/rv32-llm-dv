// rv32_rvfi: builds the RVFI retirement record from the WB stage.
//
// One record per retired instruction, trapping ones included, with field
// semantics from the riscv-formal specification (ARCHITECTURE.md 5.7):
//   - rd_addr is 0 for instructions that write no register, and rd_wdata is
//     0 whenever rd_addr is 0
//   - memory fields are word aligned with byte-lane masks
//     (RISCV_FORMAL_ALIGNED_MEM)
//   - a trap is the last instruction before the core halts, so it also sets halt
// Compiled only when RVFI is defined, so the synthesised core carries none of it.

`ifdef RVFI
module rv32_rvfi
  import rv32_pkg::*;
(
  input  logic        clk_i,
  input  logic        rst_ni,

  input  logic        valid_i,         // an instruction retires this cycle
  input  logic        trap_i,
  input  logic        rd_we_i,         // writes rd (already 0 for traps)
  input  logic [4:0]  rd_addr_i,
  input  logic [31:0] rd_wdata_i,
  input  rvfi_info_t  info_i,

  output rvfi_t       rvfi_o
);

  logic [63:0] order_q;

  always_ff @(posedge clk_i or negedge rst_ni) begin
    if (!rst_ni)      order_q <= '0;
    else if (valid_i) order_q <= order_q + 64'd1;
  end

  logic [4:0] rd_addr;
  assign rd_addr = rd_we_i ? rd_addr_i : 5'd0;

  always_comb begin
    rvfi_o.valid     = valid_i;
    rvfi_o.order     = order_q;
    rvfi_o.insn      = info_i.insn;
    rvfi_o.trap      = trap_i;
    rvfi_o.halt      = trap_i;
    rvfi_o.intr      = 1'b0;
    rvfi_o.mode      = 2'd3;               // machine mode only
    rvfi_o.ixl       = 2'd1;               // XLEN = 32
    rvfi_o.rs1_addr  = info_i.rs1_addr;
    rvfi_o.rs2_addr  = info_i.rs2_addr;
    rvfi_o.rs1_rdata = info_i.rs1_rdata;
    rvfi_o.rs2_rdata = info_i.rs2_rdata;
    rvfi_o.rd_addr   = rd_addr;
    rvfi_o.rd_wdata  = (rd_addr != 5'd0) ? rd_wdata_i : '0;
    rvfi_o.pc_rdata  = info_i.pc_rdata;
    rvfi_o.pc_wdata  = info_i.pc_wdata;
    rvfi_o.mem_addr  = info_i.mem_addr;
    rvfi_o.mem_rmask = info_i.mem_rmask;
    rvfi_o.mem_wmask = info_i.mem_wmask;
    rvfi_o.mem_rdata = info_i.mem_rdata;
    rvfi_o.mem_wdata = info_i.mem_wdata;
  end

endmodule
`endif
