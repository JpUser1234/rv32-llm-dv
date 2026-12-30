// rv32_pkg: ISA constants, decoded control and the RVFI record.
//
// Shared by every RTL module. Types only: no logic lives here.

package rv32_pkg;

  // --------------------------------------------------------------------------
  // Base opcodes, insn[6:0] (RISC-V unprivileged spec, table 24.1)
  // --------------------------------------------------------------------------
  localparam logic [6:0] OPC_LOAD     = 7'b000_0011;
  localparam logic [6:0] OPC_MISC_MEM = 7'b000_1111;
  localparam logic [6:0] OPC_OP_IMM   = 7'b001_0011;
  localparam logic [6:0] OPC_AUIPC    = 7'b001_0111;
  localparam logic [6:0] OPC_STORE    = 7'b010_0011;
  localparam logic [6:0] OPC_OP       = 7'b011_0011;
  localparam logic [6:0] OPC_LUI      = 7'b011_0111;
  localparam logic [6:0] OPC_BRANCH   = 7'b110_0011;
  localparam logic [6:0] OPC_JALR     = 7'b110_0111;
  localparam logic [6:0] OPC_JAL      = 7'b110_1111;
  localparam logic [6:0] OPC_SYSTEM   = 7'b111_0011;

  // The only two SYSTEM encodings this core accepts; everything else there
  // (CSR access, MRET, WFI, ...) is illegal.
  localparam logic [31:0] INSN_ECALL  = 32'h0000_0073;
  localparam logic [31:0] INSN_EBREAK = 32'h0010_0073;

  // funct7 values of the OP opcode
  localparam logic [6:0] F7_BASE   = 7'b000_0000;
  localparam logic [6:0] F7_ALT    = 7'b010_0000;   // SUB, SRA, SRAI
  localparam logic [6:0] F7_MULDIV = 7'b000_0001;   // M extension

  // funct3 of branches
  localparam logic [2:0] F3_BEQ  = 3'b000;
  localparam logic [2:0] F3_BNE  = 3'b001;
  localparam logic [2:0] F3_BLT  = 3'b100;
  localparam logic [2:0] F3_BGE  = 3'b101;
  localparam logic [2:0] F3_BLTU = 3'b110;
  localparam logic [2:0] F3_BGEU = 3'b111;

  // funct3 of loads and stores: [1:0] is the size, [2] marks unsigned loads
  localparam logic [1:0] SIZE_B = 2'b00;
  localparam logic [1:0] SIZE_H = 2'b01;
  localparam logic [1:0] SIZE_W = 2'b10;

  // funct3 of the M extension
  localparam logic [2:0] F3_MUL    = 3'b000;
  localparam logic [2:0] F3_MULH   = 3'b001;
  localparam logic [2:0] F3_MULHSU = 3'b010;
  localparam logic [2:0] F3_MULHU  = 3'b011;
  localparam logic [2:0] F3_DIV    = 3'b100;
  localparam logic [2:0] F3_DIVU   = 3'b101;
  localparam logic [2:0] F3_REM    = 3'b110;
  localparam logic [2:0] F3_REMU   = 3'b111;

  // --------------------------------------------------------------------------
  // Decoded control
  // --------------------------------------------------------------------------
  typedef enum logic [3:0] {
    ALU_ADD,
    ALU_SUB,
    ALU_SLL,
    ALU_SLT,
    ALU_SLTU,
    ALU_XOR,
    ALU_SRL,
    ALU_SRA,
    ALU_OR,
    ALU_AND
  } alu_op_e;

  typedef enum logic [1:0] {
    OPA_RS1,
    OPA_PC,
    OPA_ZERO
  } op_a_sel_e;

  typedef enum logic [1:0] {
    OPB_RS2,
    OPB_IMM,
    OPB_FOUR      // link address: pc + 4
  } op_b_sel_e;

  // Everything EX needs to know about an instruction. An illegal instruction
  // decodes to all zeros except `illegal`, so it has no side effects and
  // creates no hazards.
  typedef struct packed {
    logic       illegal;     // outside RV32IM, or a reserved encoding
    logic       ecall;
    logic       ebreak;
    logic       uses_rs1;    // reads rs1: takes part in hazards and RVFI
    logic       uses_rs2;
    logic       rd_we;       // writes rd (rd may still be x0)
    logic       is_branch;
    logic       is_jal;
    logic       is_jalr;
    logic       is_load;
    logic       is_store;
    logic       is_muldiv;
    op_a_sel_e  op_a;
    op_b_sel_e  op_b;
    alu_op_e    alu_op;
    logic [2:0] funct3;      // branch condition, memory size and sign, M op
  } ctrl_t;

  // --------------------------------------------------------------------------
  // RVFI (riscv-formal interface), one record per retired instruction.
  // Memory fields are word aligned with byte-lane masks
  // (RISCV_FORMAL_ALIGNED_MEM).
  // --------------------------------------------------------------------------
  typedef struct packed {
    logic        valid;
    logic [63:0] order;
    logic [31:0] insn;
    logic        trap;
    logic        halt;
    logic        intr;
    logic [1:0]  mode;
    logic [1:0]  ixl;
    logic [4:0]  rs1_addr;
    logic [4:0]  rs2_addr;
    logic [31:0] rs1_rdata;
    logic [31:0] rs2_rdata;
    logic [4:0]  rd_addr;
    logic [31:0] rd_wdata;
    logic [31:0] pc_rdata;
    logic [31:0] pc_wdata;
    logic [31:0] mem_addr;
    logic [3:0]  mem_rmask;
    logic [3:0]  mem_wmask;
    logic [31:0] mem_rdata;
    logic [31:0] mem_wdata;
  } rvfi_t;

  // The part of the RVFI record that only the RVFI port reads. The core
  // carries it from EX to WB only when RVFI is defined.
  typedef struct packed {
    logic [31:0] insn;
    logic [4:0]  rs1_addr;
    logic [4:0]  rs2_addr;
    logic [31:0] rs1_rdata;
    logic [31:0] rs2_rdata;
    logic [31:0] pc_rdata;
    logic [31:0] pc_wdata;
    logic [31:0] mem_addr;
    logic [3:0]  mem_rmask;
    logic [3:0]  mem_wmask;
    logic [31:0] mem_rdata;
    logic [31:0] mem_wdata;
  } rvfi_info_t;

endpackage
