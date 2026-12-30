// rv32_lsu: byte enables, alignment check and load extension.
//
// Two independent combinational halves:
//   request side (EX):  byte address -> word address, byte enables, store
//                       data moved into its byte lanes, misalignment flag
//   response side (MEM): read word -> selected bytes, sign or zero extended
// A misaligned access is never sent to the bus; it traps (ARCHITECTURE.md 5.6).

module rv32_lsu
  import rv32_pkg::*;
(
  // request side, EX
  input  logic [31:0] addr_i,          // byte address, rs1 + imm
  input  logic [1:0]  size_i,          // funct3[1:0]: byte, half, word
  input  logic [31:0] store_data_i,    // rs2
  output logic [31:0] bus_addr_o,      // word aligned
  output logic [3:0]  be_o,
  output logic [31:0] wdata_o,
  output logic        misaligned_o,

  // response side, MEM
  input  logic [31:0] rdata_i,         // the whole word from the bus
  input  logic [1:0]  rsp_offset_i,    // addr[1:0] of the load
  input  logic [2:0]  rsp_funct3_i,
  output logic [31:0] load_data_o
);

  // Injected defects (ARCHITECTURE.md 6.8), selected at run time with +bug=N.
  logic bug_lb3_no_sext;                       // 8: LB at offset 3 not sign-extended
  logic bug_sh2_wrong_be;                      // 9: SH at offset 2, wrong byte enables
`ifdef BUG_INJECT
  int unsigned bug_q;
  initial begin
    if (!$value$plusargs("bug=%d", bug_q)) bug_q = 0;
  end
  assign bug_lb3_no_sext  = (bug_q == 8);
  assign bug_sh2_wrong_be = (bug_q == 9);
`else
  assign bug_lb3_no_sext  = 1'b0;
  assign bug_sh2_wrong_be = 1'b0;
`endif

  // --------------------------------------------------------------------------
  // Request side
  // --------------------------------------------------------------------------
  logic [1:0] offset;

  assign offset     = addr_i[1:0];
  assign bus_addr_o = {addr_i[31:2], 2'b00};

  always_comb begin
    unique case (size_i)
      SIZE_B: begin
        be_o         = 4'b0001 << offset;
        wdata_o      = {24'b0, store_data_i[7:0]} << {offset, 3'b000};
        misaligned_o = 1'b0;
      end
      SIZE_H: begin
        be_o         = (bug_sh2_wrong_be && offset == 2'd2) ? 4'b0011 : 4'b0011 << offset;
        wdata_o      = {16'b0, store_data_i[15:0]} << {offset, 3'b000};
        misaligned_o = offset[0];
      end
      SIZE_W: begin
        be_o         = 4'b1111;
        wdata_o      = store_data_i;
        misaligned_o = (offset != 2'd0);
      end
      default: begin                           // size 11 decodes as illegal
        be_o         = 4'b0000;
        wdata_o      = '0;
        misaligned_o = 1'b0;
      end
    endcase
  end

  // --------------------------------------------------------------------------
  // Response side
  // --------------------------------------------------------------------------
  logic [15:0] shifted;                        // the addressed byte or half in bits [15:0]
  logic        sign;

  assign shifted = 16'(rdata_i >> {rsp_offset_i, 3'b000});

  always_comb begin
    unique case (rsp_funct3_i[1:0])
      SIZE_B: begin
        sign = !rsp_funct3_i[2] && shifted[7]
               && !(bug_lb3_no_sext && rsp_offset_i == 2'd3);
        load_data_o = {{24{sign}}, shifted[7:0]};
      end
      SIZE_H: begin
        sign        = !rsp_funct3_i[2] && shifted[15];
        load_data_o = {{16{sign}}, shifted[15:0]};
      end
      default: begin                           // SIZE_W
        sign        = 1'b0;
        load_data_o = rdata_i;
      end
    endcase
  end

endmodule
