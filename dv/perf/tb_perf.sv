// tb_perf: plain SystemVerilog harness for programs on rv32_core.
//
// No UVM and no coverage, so it runs fast enough for long programs
// (ARCHITECTURE.md 9.3). The memory is a plain array. By default it has zero
// wait states: every request is granted at once and answered in the next
// cycle, which is the setting for performance numbers. +delay=<n> makes it
// late by random amounts, for checking the core's stall paths.
//
// Memory map (ARCHITECTURE.md 5.2)
//   0x8000_0000, 1 MiB   RAM, loaded from +hex
//   0x1000_0000          UART transmit: a byte store prints a character
//   tohost (+tohost)     storing 1 means pass, (n << 1) | 1 failure in check n
//
// Plusargs
//   +hex=<file>             program, `objcopy -O verilog` format (required)
//   +tohost=<hex>           address of the tohost symbol (required)
//   +trace=<file>           compare every retirement with this reference trace
//                           (scripts/spike2trace.py format)
//   +expect_trap_pc=<hex>   the program must trap at exactly this instruction,
//                           then halt with nothing younger retired and no data
//                           request beyond those of the retired instructions
//   +delay=<n>              delay each grant and each response by 0 to n extra
//                           cycles, at random (default 0: zero wait states).
//                           The random numbers follow +verilator+seed.
//   +max_cycles=<n>         give up after n cycles (default 10,000,000)
//   +max_instr=<n>          with +trace: pass after n instructions, all compared
//                           (a reference trace that covers only a prefix of a
//                           long program, ARCHITECTURE.md 9.3 step 3)
//   +uart=<file>            write the UART output to this file instead of the log
//   +stack_limit=<hex>      fail if the stack pointer (x2) goes below this
//                           address: the end of the program's data (_end)
//   +step_marker=<id>       print a STEP line at each retirement of this marker
//   +waves=<file>           dump an FST waveform (builds with -DWAVES only)
//
// Store scoreboard (ARCHITECTURE.md 6.3): every write granted on the data
// port must match exactly one retired store, in order (address, byte
// enables, data lanes), and every retired store one write. The trace
// comparison cannot see a store that is issued twice with the same value;
// this can. At the end no write may be left over, except, after
// +max_instr, the up to two younger instructions already in MEM and EX.
//
// Performance markers: `slti x0, x0, <id>` retires without changing state.
// Each marker closes the open region and opens region <id>. A region counts
// the cycles and instructions from the retirement of its marker (excluded)
// to the retirement of the next marker or the end of the test (included).
//
// Output: UART text as it arrives (unless +uart), a line
//   STEP <k> cycle=<n> instret=<n>
// at the k-th retirement of the +step_marker (absolute counts), then
//   PERF marker=<id> cycles=<n> instret=<n>        one per region
//   MIX loads=<n> stores=<n> mul=<n> div=<n> taken=<n> load_use=<n>
//   STACK lowest_sp=<hex>
//   RESULT cycles=<n> instret=<n> compared=<n>
//   TEST PASSED | TEST FAILED: <reason>
// The first problem is also printed as a line starting with "ERROR:".
//
// MIX counts what the zero-wait pipeline costs depend on (ARCHITECTURE.md
// 5.4): taken = retired control transfers whose next pc is not pc + 4 (a taken
// branch or a jump: 2 cycles each), load_use = a load followed directly by an
// instruction that reads its rd (1 cycle), mul and div = M-unit operations.
// Which registers an instruction reads is decoded here from its opcode, not
// taken from the core's decoder.

module tb_perf #(
  parameter bit FAST_MUL = 1'b1
);
  import rv32_pkg::*;

  localparam logic [31:0] RAM_BASE   = 32'h8000_0000;
  localparam int unsigned RAM_WORDS  = 262144;                  // 1 MiB
  localparam logic [31:0] RAM_END    = RAM_BASE + RAM_WORDS * 4;
  localparam logic [31:0] UART_ADDR  = 32'h1000_0000;
  localparam longint unsigned WATCHDOG = 2000;                  // cycles without a retirement

  // ==========================================================================
  // Clock, reset, DUT
  // ==========================================================================
  logic clk   = 1'b0;
  logic rst_n = 1'b1;           // falls at time 0, so the asynchronous reset acts at once

  always #5 clk = !clk;

  logic        instr_req, instr_gnt, instr_rvalid;
  logic [31:0] instr_addr, instr_rdata;
  logic        data_req, data_gnt, data_we, data_rvalid;
  logic [31:0] data_addr, data_wdata, data_rdata;
  logic [3:0]  data_be;
  logic        halted;
  rvfi_t       rvfi;

  rv32_core #(
    .FAST_MUL (FAST_MUL)
  ) dut (
    .clk_i          (clk),
    .rst_ni         (rst_n),
    .instr_req_o    (instr_req),
    .instr_gnt_i    (instr_gnt),
    .instr_addr_o   (instr_addr),
    .instr_rvalid_i (instr_rvalid),
    .instr_rdata_i  (instr_rdata),
    .data_req_o     (data_req),
    .data_gnt_i     (data_gnt),
    .data_addr_o    (data_addr),
    .data_we_o      (data_we),
    .data_be_o      (data_be),
    .data_wdata_o   (data_wdata),
    .data_rvalid_i  (data_rvalid),
    .data_rdata_i   (data_rdata),
    .halted_o       (halted),
    .rvfi_o         (rvfi)
  );

  // ==========================================================================
  // Test state and reporting
  // ==========================================================================
  longint unsigned cycle = 0, instret = 0, compared = 0, last_retire_cycle = 0, max_cycles = 0;
  longint unsigned data_requests = 0, mem_retired = 0, max_instr = 0;
  bit              finished = 1'b0;
  int              uart_fd = 0;

  task automatic end_test(input bit passed, input string reason);
    if (finished) return;
    finished = 1'b1;
    if (!passed) $display("ERROR: %s", reason);
    report_regions();
    report_mix();
    $display("RESULT cycles=%0d instret=%0d compared=%0d", cycle, instret, compared);
    if (uart_fd != 0) $fclose(uart_fd);
    if (passed) $display("TEST PASSED");
    else        $display("TEST FAILED: %s", reason);
    $finish;
  endtask

  // ==========================================================================
  // Memory
  // ==========================================================================
  // Each port grants a request after a wait and answers it after a latency.
  // Both are 0 by default: gnt in the request cycle, rvalid in the next one.
  // With +delay=<n>, half of the grants and half of the responses come 1 to n
  // cycles later. Requests and responses still follow B1 to B3: the request is
  // held until gnt, one response per grant, at least one cycle after it, and
  // nothing new is granted while a response is due (the core's own B3).
  logic [31:0] ram [RAM_WORDS];
  int unsigned max_delay = 0;

  function automatic bit in_ram(input logic [31:0] addr);
    return addr >= RAM_BASE && addr < RAM_END;
  endfunction

  function automatic logic [31:0] ram_index(input logic [31:0] addr);
    return (addr - RAM_BASE) >> 2;
  endfunction

  function automatic int unsigned pick_delay();
    if (max_delay == 0 || $urandom_range(1, 0) == 0) return 0;
    return $urandom_range(max_delay, 1);
  endfunction

  // ---- instruction port ----
  int unsigned i_gnt_wait = 0;  // cycles before the next grant
  int unsigned i_rsp_wait = 0;  // cycles before the due response
  bit          i_due = 1'b0;    // granted, response not sent yet
  logic [31:0] i_rsp_data;

  // Nothing is accepted during reset.
  assign instr_gnt = rst_n && instr_req && i_gnt_wait == 0;

  initial begin
    instr_rvalid = 1'b0;
    data_rvalid  = 1'b0;
  end

  always @(posedge clk) begin
    instr_rvalid <= 1'b0;
    if (i_due) begin
      if (i_rsp_wait == 0) begin
        instr_rvalid <= 1'b1;
        instr_rdata  <= i_rsp_data;
        i_due        <= 1'b0;
      end else begin
        i_rsp_wait <= i_rsp_wait - 1;
      end
    end

    if (rst_n && instr_req && !instr_gnt) i_gnt_wait <= i_gnt_wait - 1;
    if (instr_req && instr_gnt) begin : i_accept
      int unsigned latency;
      logic [31:0] word;
      if (!in_ram(instr_addr))
        end_test(1'b0, $sformatf("instruction fetch from unmapped address %08x", instr_addr));
      word       = ram[ram_index(instr_addr)];
      latency    = pick_delay();
      i_gnt_wait <= pick_delay();
      if (latency == 0) begin
        instr_rvalid <= 1'b1;
        instr_rdata  <= word;
      end else begin
        i_due      <= 1'b1;
        i_rsp_wait <= latency - 1;
        i_rsp_data <= word;
      end
    end
  end

  // ---- data port: a store writes RAM, a load reads it, at the grant ----
  int unsigned d_gnt_wait = 0, d_rsp_wait = 0;
  bit          d_due = 1'b0;
  logic [31:0] d_rsp_data;

  typedef struct packed {
    logic [31:0] addr;
    logic [3:0]  be;
    logic [31:0] data;
  } bus_write_t;
  bus_write_t bus_writes [$];        // granted writes not yet matched by a retired store

  assign data_gnt = rst_n && data_req && d_gnt_wait == 0;

  always @(posedge clk) begin
    data_rvalid <= 1'b0;
    if (d_due) begin
      if (d_rsp_wait == 0) begin
        data_rvalid <= 1'b1;
        data_rdata  <= d_rsp_data;
        d_due       <= 1'b0;
      end else begin
        d_rsp_wait <= d_rsp_wait - 1;
      end
    end

    if (rst_n && data_req && !data_gnt) d_gnt_wait <= d_gnt_wait - 1;
    if (data_req && data_gnt) begin : d_accept
      int unsigned latency;
      logic [31:0] word;
      data_requests++;
      if (data_we) bus_writes.push_back('{data_addr, data_be, data_wdata});
      word = '0;
      if (in_ram(data_addr)) begin
        if (data_we) begin
          for (int b = 0; b < 4; b++)
            if (data_be[b]) ram[ram_index(data_addr)][8*b +: 8] <= data_wdata[8*b +: 8];
        end else begin
          word = ram[ram_index(data_addr)];
        end
      end else if (data_addr == UART_ADDR) begin
        if (data_we && data_be[0]) begin
          if (uart_fd != 0) begin
            $fwrite(uart_fd, "%c", data_wdata[7:0]);
            $fflush(uart_fd);
          end else begin
            $write("%c", data_wdata[7:0]);
            $fflush();
          end
        end
      end else begin
        end_test(1'b0, $sformatf("data access to unmapped address %08x", data_addr));
      end
      latency    = pick_delay();
      d_gnt_wait <= pick_delay();
      if (latency == 0) begin
        data_rvalid <= 1'b1;
        data_rdata  <= word;
      end else begin
        d_due      <= 1'b1;
        d_rsp_wait <= latency - 1;
        d_rsp_data <= word;
      end
    end
  end

  // Loads `objcopy -O verilog` output: "@<address>" lines and hex bytes.
  task automatic load_hex(input string path);
    int          fd;
    string       tok;
    logic [31:0] addr;
    logic [31:0] value;
    fd = $fopen(path, "r");
    if (fd == 0) $fatal(1, "cannot open +hex=%s", path);
    addr = RAM_BASE;
    while ($fscanf(fd, "%s", tok) == 1) begin
      if (tok.substr(0, 0) == "@") begin
        addr = tok.substr(1, tok.len() - 1).atohex();
      end else begin
        value = tok.atohex();
        if (!in_ram(addr)) $fatal(1, "+hex: byte outside RAM at %08x", addr);
        ram[ram_index(addr)][8*addr[1:0] +: 8] = value[7:0];
        addr = addr + 32'd1;
      end
    end
    $fclose(fd);
  endtask

  // ==========================================================================
  // Reference trace comparison
  // ==========================================================================
  int trace_fd;

  function automatic string fmt_rvfi(input rvfi_t r);
    return $sformatf("pc %08x insn %08x rd x%0d=%08x rmask %b wmask %b addr %08x wdata %08x trap %0d",
                     r.pc_rdata, r.insn, r.rd_addr, r.rd_wdata, r.mem_rmask, r.mem_wmask,
                     r.mem_addr, r.mem_wdata, r.trap);
  endfunction

  task automatic compare_with_trace(input rvfi_t r);
    logic [31:0] pc, insn, rd_wdata, mem_addr, mem_wdata, exp_lanes, lane_mask;
    int          rd, n, size;
    string       mem_op, expected, why;
    logic [3:0]  exp_mask;

    n = $fscanf(trace_fd, "%h %h %d %h %s %h %h", pc, insn, rd, rd_wdata, mem_op, mem_addr, mem_wdata);
    if (n != 7) begin
      end_test(1'b0, $sformatf("trace ended, but the core retired %s", fmt_rvfi(r)));
      return;
    end
    expected = $sformatf("%08x %08x %0d %08x %s %08x %08x",
                         pc, insn, rd, rd_wdata, mem_op, mem_addr, mem_wdata);

    why = "";
    size = (mem_op.len() == 2 && mem_op != "--") ? mem_op.substr(1, 1).atoi() : 0;
    exp_mask  = 4'((1 << size) - 1) << mem_addr[1:0];
    exp_lanes = mem_wdata << {mem_addr[1:0], 3'b000};
    for (int b = 0; b < 4; b++) lane_mask[8*b +: 8] = {8{exp_mask[b]}};

    if (r.trap)                                      why = "unexpected trap";
    else if (r.pc_rdata != pc)                       why = "pc";
    else if (r.insn != insn)                         why = "insn";
    else if (rd != 0 && (r.rd_addr != 5'(rd) || r.rd_wdata != rd_wdata)) why = "rd write";
    else if (rd == 0 && r.rd_addr != 5'd0)           why = "unexpected rd write";
    else if (mem_op == "--") begin
      if (r.mem_rmask != 4'b0 || r.mem_wmask != 4'b0) why = "unexpected memory access";
    end else if (mem_op.substr(0, 0) == "L") begin
      if (r.mem_rmask != exp_mask || r.mem_wmask != 4'b0 || r.mem_addr != {mem_addr[31:2], 2'b00})
        why = "load address or size";
    end else if (mem_op.substr(0, 0) == "S") begin
      if (r.mem_wmask != exp_mask || r.mem_rmask != 4'b0 || r.mem_addr != {mem_addr[31:2], 2'b00})
        why = "store address or size";
      else if ((r.mem_wdata & lane_mask) != (exp_lanes & lane_mask))
        why = "store data";
    end else begin
      why = $sformatf("bad mem_op '%s' in trace", mem_op);
    end

    if (why != "") begin
      $display("ERROR: trace mismatch (%s) at instruction %0d, cycle %0d", why, compared, cycle);
      $display("  expected  %s", expected);
      $display("  retired   %s", fmt_rvfi(r));
      end_test(1'b0, $sformatf("trace mismatch (%s) at pc %08x", why, r.pc_rdata));
      return;
    end
    compared++;
  endtask

  // ==========================================================================
  // Performance regions
  // ==========================================================================
  longint unsigned region_cycles  [int];
  longint unsigned region_instret [int];
  int              open_region = -1;
  longint unsigned open_cycle = 0, open_instret = 0;

  function automatic void close_region();
    if (open_region < 0) return;
    if (!region_cycles.exists(open_region)) begin
      region_cycles[open_region]  = 0;
      region_instret[open_region] = 0;
    end
    region_cycles[open_region]  += cycle - open_cycle;
    region_instret[open_region] += instret - open_instret;
    open_region = -1;
  endfunction

  function automatic void report_regions();
    close_region();
    foreach (region_cycles[id])
      $display("PERF marker=%0d cycles=%0d instret=%0d", id, region_cycles[id], region_instret[id]);
  endfunction

  // ==========================================================================
  // Instruction mix and stack depth (statistics, not checks of the core)
  // ==========================================================================
  localparam logic [6:0] OPC_LOAD = 7'b0000011, OPC_STORE = 7'b0100011, OPC_OP = 7'b0110011,
                         OPC_OP_IMM = 7'b0010011, OPC_BRANCH = 7'b1100011, OPC_JALR = 7'b1100111;

  longint unsigned n_loads = 0, n_stores = 0, n_mul = 0, n_div = 0, n_taken = 0, n_load_use = 0;
  logic [4:0]      prev_load_rd = '0;      // rd of the previous retirement if it was a load
  logic [31:0]     lowest_sp = '1, stack_limit = '0;
  bit              has_stack_limit = 1'b0;

  // Register reads by instruction format (RISC-V unprivileged ISA, chapter 2)
  function automatic bit reads_rs1(input logic [31:0] insn);
    return insn[6:0] inside {OPC_LOAD, OPC_STORE, OPC_OP, OPC_OP_IMM, OPC_BRANCH, OPC_JALR};
  endfunction

  function automatic bit reads_rs2(input logic [31:0] insn);
    return insn[6:0] inside {OPC_STORE, OPC_OP, OPC_BRANCH};
  endfunction

  function automatic void count_mix(input rvfi_t r);
    logic [6:0] opc;
    opc = r.insn[6:0];
    if (prev_load_rd != 5'd0 &&
        ((reads_rs1(r.insn) && r.insn[19:15] == prev_load_rd) ||
         (reads_rs2(r.insn) && r.insn[24:20] == prev_load_rd)))
      n_load_use++;
    prev_load_rd = (opc == OPC_LOAD) ? r.insn[11:7] : 5'd0;
    if (opc == OPC_LOAD)  n_loads++;
    if (opc == OPC_STORE) n_stores++;
    if (opc == OPC_OP && r.insn[31:25] == 7'b0000001) begin
      if (r.insn[14]) n_div++;            // funct3 4 to 7: DIV, DIVU, REM, REMU
      else            n_mul++;
    end
    if (r.pc_wdata != r.pc_rdata + 32'd4) n_taken++;
  endfunction

  // Store scoreboard: the oldest unmatched bus write against a retired store.
  task automatic match_store(input rvfi_t r);
    bus_write_t w;
    logic [31:0] lanes;
    if (bus_writes.size() == 0) begin
      end_test(1'b0, $sformatf("store scoreboard: a store retired without a write on the data port: %s",
                               fmt_rvfi(r)));
      return;
    end
    w = bus_writes.pop_front();
    for (int b = 0; b < 4; b++) lanes[8*b +: 8] = {8{w.be[b]}};
    if (w.addr != r.mem_addr || w.be != r.mem_wmask || (w.data & lanes) != (r.mem_wdata & lanes))
      end_test(1'b0, $sformatf("store scoreboard: bus write addr %08x be %b data %08x, but the retired store is %s",
                               w.addr, w.be, w.data, fmt_rvfi(r)));
  endtask

  function automatic void report_mix();
    $display("MIX loads=%0d stores=%0d mul=%0d div=%0d taken=%0d load_use=%0d",
             n_loads, n_stores, n_mul, n_div, n_taken, n_load_use);
    if (lowest_sp != '1) $display("STACK lowest_sp=%08x", lowest_sp);
  endfunction

  // ==========================================================================
  // Retirement monitor
  // ==========================================================================
  logic [31:0] tohost, expect_trap_pc;
  bit          has_trace = 1'b0, expect_trap = 1'b0, trapped = 1'b0;
  string       extra;        // a trace record left over at the end
  int          step_marker = -1;
  longint unsigned n_steps = 0;

  always @(posedge clk) begin
    if (rst_n && !finished) begin
      cycle++;

      if (rvfi.valid) begin
        instret++;
        last_retire_cycle = cycle;
        if (rvfi.mem_rmask != 4'b0 || rvfi.mem_wmask != 4'b0) mem_retired++;

        if (trapped)
          end_test(1'b0, $sformatf("instruction retired after the trap: %s", fmt_rvfi(rvfi)));

        if (has_trace && !rvfi.trap) compare_with_trace(rvfi);
        if (!rvfi.trap) count_mix(rvfi);
        if (!rvfi.trap && rvfi.mem_wmask != 4'b0) match_store(rvfi);

        if (rvfi.rd_addr == 5'd2 && !rvfi.trap) begin
          if (rvfi.rd_wdata < lowest_sp) lowest_sp = rvfi.rd_wdata;
          if (has_stack_limit && rvfi.rd_wdata < stack_limit)
            end_test(1'b0, $sformatf("stack overflow: sp = %08x is below +stack_limit %08x at pc %08x",
                                     rvfi.rd_wdata, stack_limit, rvfi.pc_rdata));
        end

        // slti x0, x0, <id>: opcode OP-IMM, funct3 010, rd = rs1 = x0
        if ((rvfi.insn & 32'h000F_FFFF) == 32'h0000_2013) begin
          close_region();
          open_region  = int'(rvfi.insn[31:20]);
          open_cycle   = cycle;
          open_instret = instret;
          if (open_region == step_marker) begin
            $display("STEP %0d cycle=%0d instret=%0d", n_steps, cycle, instret);
            n_steps++;
          end
        end

        if (max_instr != 0 && instret == max_instr && !finished) begin
          if (bus_writes.size() > 2)
            end_test(1'b0, $sformatf("store scoreboard: %0d bus writes with no retired store",
                                     bus_writes.size()));
          else if (compared == max_instr)
            end_test(1'b1, "");
          else
            end_test(1'b0, $sformatf("+max_instr=%0d reached with %0d instructions compared",
                                     max_instr, compared));
        end

        if (rvfi.trap) begin
          if (expect_trap && rvfi.pc_rdata == expect_trap_pc) trapped = 1'b1;
          else end_test(1'b0, $sformatf("unexpected trap: %s", fmt_rvfi(rvfi)));
        end

        if (rvfi.mem_wmask != 4'b0 && rvfi.mem_addr == {tohost[31:2], 2'b00}) begin
          if (expect_trap)
            end_test(1'b0, "the program wrote tohost instead of trapping");
          else if (rvfi.mem_wdata == 32'd1) begin
            if (has_trace && $fscanf(trace_fd, "%s", extra) == 1)
              end_test(1'b0, "tohost written before the end of the trace");
            else if (has_trace && compared == 0)
              end_test(1'b0, "no instruction was compared with the trace");
            else if (bus_writes.size() != 0)
              end_test(1'b0, $sformatf("store scoreboard: %0d bus writes with no retired store",
                                       bus_writes.size()));
            else
              end_test(1'b1, "");
          end else begin
            end_test(1'b0, $sformatf("tohost = %0d: failure in check %0d",
                                   rvfi.mem_wdata, rvfi.mem_wdata >> 1));
          end
        end
      end

      // After a trap the pipeline is empty, so every data request must belong
      // to a retired load or store: the trapping instruction sent none.
      if (halted && !finished) begin
        if (!trapped)
          end_test(1'b0, "halted without the expected trap");
        else if (data_requests != mem_retired)
          end_test(1'b0, $sformatf("%0d data requests for %0d retired loads and stores",
                                   data_requests, mem_retired));
        else
          end_test(1'b1, "");
      end
      if (cycle - last_retire_cycle > WATCHDOG)
        end_test(1'b0, $sformatf("watchdog: no retirement for %0d cycles", WATCHDOG));
      if (cycle >= max_cycles)
        end_test(1'b0, $sformatf("timeout after %0d cycles", max_cycles));
    end
  end

  // ==========================================================================
  // Start
  // ==========================================================================
  initial begin
    string hex_path, trace_path, waves_path, uart_path;

    if (!$value$plusargs("hex=%s", hex_path)) $fatal(1, "missing +hex=<file>");
    if (!$value$plusargs("tohost=%h", tohost)) $fatal(1, "missing +tohost=<hex>");
    expect_trap = $value$plusargs("expect_trap_pc=%h", expect_trap_pc);
    if (!$value$plusargs("max_cycles=%d", max_cycles)) max_cycles = 10_000_000;
    if (!$value$plusargs("delay=%d", max_delay)) max_delay = 0;
    if (max_delay > 0) $display("NOTE: memory delays of up to %0d cycles", max_delay);
    if ($value$plusargs("max_instr=%d", max_instr)) begin
      if (!$test$plusargs("trace=")) $fatal(1, "+max_instr needs +trace");
      $display("NOTE: the test ends after %0d instructions (+max_instr)", max_instr);
    end
    has_stack_limit = $value$plusargs("stack_limit=%h", stack_limit);
    if (!$value$plusargs("step_marker=%d", step_marker)) step_marker = -1;
    if ($value$plusargs("uart=%s", uart_path)) begin
      uart_fd = $fopen(uart_path, "w");
      if (uart_fd == 0) $fatal(1, "cannot write +uart=%s", uart_path);
    end

    has_trace = $value$plusargs("trace=%s", trace_path);
    if (has_trace) begin
      trace_fd = $fopen(trace_path, "r");
      if (trace_fd == 0) $fatal(1, "cannot open +trace=%s", trace_path);
    end

`ifdef WAVES
    if ($value$plusargs("waves=%s", waves_path)) begin
      $dumpfile(waves_path);
      $dumpvars(0, tb_perf);
    end
`else
    if ($value$plusargs("waves=%s", waves_path))
      $display("NOTE: +waves ignored, this simulator was built without -DWAVES");
`endif

    rst_n = 1'b0;

    // Spike starts with zeroed memory; so does this harness.
    foreach (ram[i]) ram[i] = '0;
    load_hex(hex_path);

    repeat (5) @(posedge clk);
    rst_n <= 1'b1;
  end

endmodule
