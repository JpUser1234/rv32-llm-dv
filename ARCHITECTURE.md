# rv32-llm-dv — Architecture

A small RV32IM processor, verified with UVM, that runs a real (tiny) language model.

The processor is deliberately simple. The verification environment is the product: a verification plan, UVM environments at block and core level, instruction-by-instruction comparison against a reference simulator, functional coverage, formal checks, injected bugs, and a regression database. The language model is the final acceptance test.

This document is the specification for the coding agent. When code and this document disagree, stop and ask the owner; do not silently change either one.

---

## 1. Fixed decisions

| # | Decision | Reason |
|---|---|---|
| D1 | ISA is **RV32IM, machine mode only**. No compressed instructions, CSRs, interrupts, caches, MMU or FPU. | It is the smallest ISA that runs int8 inference at a usable speed. Every feature left out is a feature that does not need verifying. |
| D2 | 5-stage in-order pipeline: IF, ID, EX, MEM, WB. | Hazards and forwarding give the verification something real to find. |
| D3 | Both memory ports use a **req/gnt/rvalid handshake (OBI subset)**. | Random bus delays expose pipeline bugs that an ideal memory hides. |
| D4 | The core exposes **RVFI** (RISC-V Formal Interface). | One retirement port feeds the UVM scoreboard, coverage and formal. |
| D5 | The reference model is **Spike**, used through a pre-generated trace file. | It is independent of this project, and a file needs no C++ linking into the simulator. |
| D6 | UVM runs on **Verilator 5.054**, with the Accellera UVM 2020-3.2 branch for Verilator. | Free, scriptable, runs in CI. It supports constraints, covergroups with crosses, and SVA. |
| D7 | The workload is **stories260K** (260,032 parameters, Llama architecture) in int8. | It fits in 1 MiB of RAM and produces readable text. |
| D8 | Regression results go into **MariaDB/MySQL**. | Pass rates, failure triage, coverage holes and CPI trends are relational queries. |

### Relationship to `swedishembedded/brain`

The idea started from [brain](https://github.com/swedishembedded/brain). Brain is not a model: it is an AI engine, more than 1.5 million lines of Rust, that needs an operating system and a CPU JIT or GPU backend. It cannot run on this core. It can, however, **train** a tiny GPT that does. That is extension E2 (section 11).

### Relevance to a design verification role

| Requested experience | Where it is shown |
|---|---|
| Logic design, architecture | `rtl/`, section 5 |
| Verification plans, testbenches, coverage | `docs/vplan.md`, `dv/`, section 6 |
| SystemVerilog, UVM | `dv/block_muldiv`, `dv/core` |
| Simulation, performance analysis, debug | sections 6.8, 8 and 9 |
| Python, shell, Linux | `scripts/`, `Makefile`, CI |
| MySQL | `scripts/db/`, section 8 |

---

## 2. Rules for the coding agent

Copy this section into `AGENTS.md` in the first commit.

1. Work **one phase at a time** (section 10). Do not start a phase until every acceptance check of the previous one passes. Stop at the end of each phase and report.
2. Never weaken a check to make a test pass. If a scoreboard, assertion or coverage goal fails, find the cause. Changing the checker needs the owner's approval and a written reason.
3. The checker must not share logic with the design. Do not copy RTL expressions into the predictor, and do not derive expected values from DUT signals.
4. Every bug found gets a file in `docs/bugs/NNN-title.md`: symptom, seed, waveform window, first wrong cycle. **Leave "Root cause" and "Lesson" empty for the owner to write.**
5. Every random test must reproduce from `(git sha, test name, seed)`.
6. RTL is synthesizable SystemVerilog: `always_ff`, `always_comb`, `logic`, no latches, no `#` delays, no `initial` blocks outside `` `ifdef `` simulation guards. `verilator --lint-only -Wall` on `rtl/` must be clean, and each waiver needs a comment.
7. Third-party code goes in `third_party/` as pinned submodules and is never edited.
8. State what was run and what was not. Do not report a result that was not produced by a command in this repository.
9. Code already written for a university group project may be imported only into `rtl/`, with its authors credited in `NOTICE.md`.

---

## 3. Repository layout

```
rv32-llm-dv/
├── AGENTS.md  ARCHITECTURE.md  README.md  NOTICE.md  Makefile
├── rtl/
│   ├── rv32_pkg.sv            types, opcodes, control structs
│   ├── rv32_core.sv           pipeline top
│   ├── rv32_fetch.sv          PC, request logic, 2-entry FIFO
│   ├── rv32_decode.sv         combinational decoder, illegal detection
│   ├── rv32_regfile.sv        2R1W, x0 hardwired, write-first
│   ├── rv32_alu.sv
│   ├── rv32_muldiv.sv         M extension, valid/ready
│   ├── rv32_lsu.sv            byte enables, alignment, sign extension
│   └── rv32_rvfi.sv           retirement record, `ifdef RVFI
├── dv/
│   ├── common/                clock/reset interface, base test, report catcher
│   ├── block_muldiv/          UVM environment 1
│   ├── core/
│   │   ├── agents/obi/        reactive memory agent
│   │   ├── agents/rvfi/       passive retirement agent
│   │   ├── env/               config, scoreboards, coverage, env
│   │   ├── gen/               random program generator
│   │   ├── sva/               bound assertions
│   │   └── tests/
│   ├── formal/                riscv-formal wrapper and checks.cfg
│   └── perf/                  small non-UVM harness for the LLM
├── sw/
│   ├── common/                crt0.S, link.ld, runtime
│   ├── directed/              hand-written assembly tests
│   ├── riscv_test_env/        riscv_test.h that needs no CSRs
│   └── llm/                   int8 inference engine, host and target builds
├── scripts/
│   ├── setup.sh  spike2trace.py  regress.py  cov_report.py  export_model.py
│   └── db/schema.sql  db/queries.sql  compose.yaml
├── docs/
│   ├── vplan.md  results.md
│   └── bugs/
└── third_party/               uvm-verilator, riscv-tests, riscv-formal
```

---

## 4. Toolchain

`scripts/setup.sh` installs into `.tools/` and checks versions. The owner's machine runs Arch Linux; CI runs Ubuntu 24.04. The cross-compiler prefix differs between them, so it is a Makefile variable: `CROSS ?= riscv64-elf-` on Arch, `riscv64-unknown-elf-` on Ubuntu.

| Tool | Version | Source |
|---|---|---|
| Verilator | tag `v5.054` | build from source |
| UVM | branch `uvm-2020-3.2-vlt` | `github.com/chipsalliance/uvm-verilator` |
| Z3 | any recent | needed at **run time**: Verilator calls it to solve constraints |
| Spike | pin the commit | build `riscv-software-src/riscv-isa-sim`, submodules included |
| GCC | multilib with `rv32im/ilp32` | `$(CROSS)gcc -march=rv32im -mabi=ilp32 -print-libgcc-file-name` must print an rv32im path |
| Yosys, SymbiYosys | OSS CAD Suite | formal phase only |
| MariaDB | 10.11 or later | `scripts/compose.yaml` |

### Known pitfalls

All but the last were hit while testing this flow, before this document was written.

- **Do not use the `verilator` pip wheel.** It simulates, but it ships without the coverage-merge binary, so `verilator_coverage` fails.
- UVM's DPI file needs `--vpi`; without it the link fails with undefined `vpi_*` symbols.
- **The simulator exits with code 0 even when there are `UVM_ERROR`s.** Pass or fail must come from the log (section 8).
- Each `randomize()` with constraints takes about 10 ms, because it goes through an external solver. Randomize knobs once per test, then use `$urandom_range` per transaction.
- A UVM build takes 1.5 to 3 minutes on 2 cores even with `-O0`. Build once per RTL configuration and select tests, seeds and injected bugs with plusargs.
- Without a filter, `--coverage` also instruments the UVM library. Exclude it with a `.vlt` file whose first line is `` `verilator_config `` and whose second is `coverage_off -file "*/uvm-verilator/*"`.
- The UVM library itself triggers width warnings, which stop the build by default. Use `-Wno-fatal` for the testbench build and keep `rtl/` strict in the separate lint step.
- Verilator is mostly two-state, so X-propagation bugs stay hidden. Build with `--x-initial unique --x-assign unique` and run with `+verilator+rand+reset+2` so uninitialized state gets random values.

Reference build line:

```sh
verilator --binary --vpi --timing --assert --coverage -j 0 \
  -Wno-fatal --x-initial unique --x-assign unique -CFLAGS "-O0" \
  +incdir+$(UVM)/src dv/common/coverage.vlt \
  $(UVM)/src/uvm_pkg.sv $(UVM)/src/dpi/uvm_dpi.cc \
  -f rtl/rtl.f -f dv/core/core.f --top-module tb_top -o sim
```

---

## 5. Design under test

### 5.1 System view

```
              ┌──────────────────── rv32_core ────────────────────┐
              │  IF ──► ID ──► EX ──────────► MEM ──► WB ──► RVFI ├──► scoreboard,
              │  ▲             │ ▲  muldiv     ▲      │           │    coverage, formal
              │  └── redirect ─┘ └─ forwarding ┴──────┘           │
              └───┬────────────────┬───────────────▲──────────────┘
                  │ I-port (OBI)   │ D-port req    │ D-port rsp
                  ▼                ▼               │
              ┌───────────────── memory ──────────────────┐
              │ UVM: reactive agents over a shared model  │
              │ perf harness: plain array, zero wait      │
              └───────────────────────────────────────────┘
```

### 5.2 Memory map and program contract

| Address | Meaning |
|---|---|
| `0x8000_0000`, 1 MiB | RAM: code, data, weights, stack. Reset PC is `0x8000_0000`. |
| `0x1000_0000` | UART transmit, byte store, always ready. Spike maps its UART at the same address, so the same ELF runs on both. |
| symbol `tohost` (in RAM) | Storing `1` means pass. Storing `(n << 1) \| 1` means failure in check `n`. |

The test runner reads the address of `tohost` from the ELF and passes it as `+tohost=<hex>`. Programs end with that store and then spin.

**Performance markers.** Programs mark regions with `slti x0, x0, <id>`. It writes to x0, so it changes no state, Spike treats it as a no-op, and the harness sees it on RVFI. This gives cycle counts per region without CSRs and without breaking the comparison with Spike.

### 5.3 Core interface

```systemverilog
module rv32_core #(
  parameter logic [31:0] RESET_PC = 32'h8000_0000,
  parameter bit          FAST_MUL = 1'b1        // 0: iterative multiplier
)(
  input  logic        clk_i,
  input  logic        rst_ni,
  // instruction port, read only
  output logic        instr_req_o,
  input  logic        instr_gnt_i,
  output logic [31:0] instr_addr_o,
  input  logic        instr_rvalid_i,
  input  logic [31:0] instr_rdata_i,
  // data port
  output logic        data_req_o,
  input  logic        data_gnt_i,
  output logic [31:0] data_addr_o,              // word aligned
  output logic        data_we_o,
  output logic [3:0]  data_be_o,
  output logic [31:0] data_wdata_o,
  input  logic        data_rvalid_i,
  input  logic [31:0] data_rdata_i,
  output logic        halted_o
`ifdef RVFI
  , output rv32_pkg::rvfi_t rvfi_o
`endif
);
```

**Bus rules.** Each one becomes an assertion.

- **B1** Once `req` is high, `req`, address and all request signals stay stable until `gnt`.
- **B2** Every granted request gets exactly one `rvalid`, in order, at least one cycle after its `gnt`. Writes get one too.
- **B3** At most one transaction is outstanding per port. A new request may be raised in the same cycle as the `rvalid` that completes the previous one.
- **B4** There are no bus errors.

### 5.4 Pipeline

| Stage | Work |
|---|---|
| IF | Generate the PC, issue fetches, fill a 2-entry fall-through FIFO |
| ID | Decode, read registers, build the immediate, flag illegal instructions |
| EX | Select forwarded operands, ALU, resolve branches, M unit, **D-port request phase** |
| MEM | **D-port response phase**, load alignment and sign extension |
| WB | Write the register file, emit the RVFI record |

**Flow control.** Every pipeline register carries a `valid` bit. A stage advances with a local handshake, not a global stall signal:

```
stage_ready = !stage_valid || (stage_done && next_stage_ready)
```

`stage_done` is always 1 in ID and WB. In EX it waits for operands, for the M unit, and for `data_gnt_i`. In MEM it waits for `data_rvalid_i`.

**Hazards.**

- Forward to EX from MEM (non-load results only) and from WB. MEM wins when both match. Never forward from x0.
- A load's consumer waits in EX until the load reaches WB: one bubble with zero-wait memory.
- The register file is write-first, so an instruction in ID sees the value being written by WB.
- **Operand capture.** If EX stalls while a producer sits in WB, that producer leaves on the next cycle and its value would be lost. While EX is stalled, write forwarded operands back into the ID/EX register.

**Branches.** Predict not taken and resolve in EX. A redirect fires once, in the cycle EX completes. It flushes IF and ID and drives `instr_addr_o` combinationally, so a taken branch costs 2 cycles with zero-wait memory.

**Redirect with a fetch in flight.** By B1 and B2, an issued fetch cannot be cancelled. If a request is pending or outstanding at redirect, set a `kill` bit and drop its response on arrival. B3 guarantees that one bit is enough.

**Data requests.** Raise `data_req_o` only when operands are ready, MEM can accept the instruction, and the access is aligned. EX is never on a wrong path, because branches and traps resolve there and only younger instructions are flushed.

### 5.5 M unit

```systemverilog
module rv32_muldiv #(parameter bit FAST_MUL = 1'b1)(
  input  logic clk_i, rst_ni,
  input  logic req_valid_i,  output logic req_ready_o,
  input  logic [2:0] op_i,                       // funct3
  input  logic [31:0] a_i, b_i,
  output logic rsp_valid_o,  input  logic rsp_ready_i,
  output logic [31:0] result_o
);
```

- Multiply: registered 33×33 signed product when `FAST_MUL=1`, radix-2 iterative otherwise.
- Divide: radix-2 restoring, one quotient bit per cycle.
- Division by zero returns all ones (quotient) or the dividend (remainder). `INT_MIN / -1` returns `INT_MIN`, remainder 0. Neither traps.
- `result_o` stays stable while `rsp_valid_o && !rsp_ready_i`.

### 5.6 Traps

Illegal instructions, misaligned accesses, misaligned taken-branch targets, `ECALL` and `EBREAK` trap. The instruction retires with `rvfi.trap = 1`, writes no register or memory, younger instructions are flushed, and `halted_o` stays high until reset. There is no trap handler. `FENCE` is a no-op; everything outside RV32IM, including all CSR instructions, is illegal.

### 5.7 RVFI

One record per retired instruction, emitted from WB, with field semantics from the riscv-formal specification: `valid, order, insn, trap, halt, intr, mode, ixl, rs1/rs2 addr+rdata, rd addr+wdata, pc_rdata, pc_wdata, mem_addr, mem_rmask, mem_wmask, mem_rdata, mem_wdata`.

`rd_wdata` is 0 when `rd_addr` is 0. Memory fields are word aligned with byte-lane masks (`RISCV_FORMAL_ALIGNED_MEM`).

---

## 6. Verification architecture

### 6.1 Layers

| Layer | Finds | Phase |
|---|---|---|
| Lint, SVA on every simulation | Structural and protocol errors, at the cycle they happen | all |
| UVM block environment for `rv32_muldiv` | Arithmetic corner cases, handshake errors | 1 |
| Directed programs and `riscv-tests` | Basic ISA errors | 2 |
| UVM core environment, random programs vs Spike | Hazards, forwarding, stalls, flushes | 3 |
| Injected bugs | Holes in the verification itself | 3 |
| LLM end to end | Anything that survives hundreds of millions of cycles of real code | 4 |
| Formal, riscv-formal | Rare corner cases within a bounded depth | 5 |

`docs/vplan.md` drives all of it. Each row has: ID, feature, spec reference, stimulus, checker, coverage bins, status. A feature without a checker **and** a coverage bin is not verified. Write the plan for a phase before its testbench.

### 6.2 Environment 1: `block_muldiv`

A standard active UVM agent: sequence item, sequencer, driver, monitor, scoreboard, coverage subscriber.

- **Item:** `op`, `a`, `b`, request gap, response stall. Operands use `dist` to favour `0`, `1`, `-1`, `INT_MIN` and `INT_MAX`.
- **Predictor:** plain SystemVerilog arithmetic on 64-bit signed values, with the two division special cases written from the ISA text.
- **Coverage:** `op × class(a) × class(b)`, response stall length, back-to-back requests.
- **Tests:** `muldiv_rand_test`, `muldiv_corner_test` (factory override of the sequence), `muldiv_stall_test`.

### 6.3 Environment 2: `core`

```
 random_program_test                             one simulator binary, two uses
 (UVM sequence, no DUT activity)
        │ prog.S
        ▼
   gcc ──► prog.elf ──► spike --log-commits ──► spike2trace.py ──► prog.trace
              │ prog.hex                                              │
              ▼                                                       ▼
 ┌──────────────────────────── core_env ──────────────────────────────────────┐
 │  ibus_agent (reactive) ─┐                                                  │
 │                         ├─ mem_model        rvfi_agent (passive)           │
 │  dbus_agent (reactive) ─┘                     │                            │
 │        │ observed writes                      ├──► isa_scoreboard ◄── trace│
 │        └────────────────► store_scoreboard ◄──┤                            │
 │                                               └──► core_coverage           │
 └──────────────────────────────── rv32_core + bound SVA ─────────────────────┘
```

| Component | Responsibility |
|---|---|
| `core_env_cfg` | Virtual interfaces, delay profiles, file paths, limits. Randomized once per test. |
| `obi_agent #(READ_ONLY)` | Used twice. The monitor samples requests and responses; the driver answers them as a memory with random delays. |
| `mem_model` | `uvm_object` holding a sparse byte memory shared by both agents. Loaded from `prog.hex`. |
| `rvfi_agent` | Passive. Turns each retired instruction into an `rvfi_item`. |
| `isa_scoreboard` | Compares every `rvfi_item` with the next trace record, in order. |
| `store_scoreboard` | Checks that every write on the D-port matches exactly one retired store, and the reverse. Catches duplicated and wrong-path stores, which the trace comparison cannot see. |
| `core_coverage` | Functional coverage (section 6.6). |

**Delay profiles** for `gnt` and `rvalid`: `ZERO`, `SHORT` (0–3 cycles), `LONG` (0–20), `MIXED`. The profile is a randomized knob; per-transaction delays use `$urandom_range`.

**End of test:** the store to `tohost` is observed, or `halted_o` rises, or a watchdog fires after 2,000 cycles without a retirement. The scoreboard must also report a **non-zero number of compared instructions**; a test that compares nothing fails.

### 6.4 Reference trace

```sh
spike --isa=rv32im -m0x80000000:0x100000 --log-commits --log=prog.log prog.elf
```

Spike prints one line per instruction:

```
core   0: 3 0x8000000c (0x02b54633) x12 0xffffffff
core   0: 3 0x8000001c (0x00828683) x13 0x00000005 mem 0x80000088
core   0: 3 0x80000020 (0x00a29723) mem 0x8000008e 0x0005
```

`spike2trace.py` converts it into fixed fields that SystemVerilog reads with `$fscanf`:

```
<pc> <insn> <rd> <rd_wdata> <mem_op> <mem_addr> <mem_wdata>
```

- Drop everything before the first instruction at `0x80000000`. Spike runs a short boot ROM at `0x1000` first.
- A load prints only an address. A store also prints data, and the number of hex digits gives its size.
- Stop at the store to `tohost`. Spike keeps running the final spin loop for a while, so the tail is not meaningful.
- Fail on any line the parser does not recognize.

Programs that trap on purpose do not use the trace. They pass `+expect_trap_pc=<hex>`, and the scoreboard checks that exactly that instruction trapped.

### 6.5 Random program generator

A UVM sequence of `rv_instr_item`s, written to `prog.S`. It is original work on purpose: `riscv-dv` is the industry reference, but its documented simulators are commercial.

- **Item fields:** operation, `rd`, `rs1`, `rs2`, immediate.
- **Register bias:** pick `rs1`/`rs2` from the last three destinations about 60% of the time, to create hazards.
- **Reserved registers:** `x31` data base, `x30` loop counter. Random instructions never write them.
- **Memory:** every access is `offset(x31)` inside a 2 KiB region and aligned to its size.
- **Control flow must terminate:** random branches and jumps go forward only. Backward branches come only from a loop template that counts `x30` down.
- **Data hazards on addresses:** a template copies `x31` into a random register just before a load or store that uses it.
- **Epilogue:** store all registers to memory, then write `tohost`.
- **Length:** 300 to 500 instructions. More seeds are better than longer programs (see the solver cost in section 4).

### 6.6 Functional coverage

| Covergroup | Content |
|---|---|
| `cg_instr` | All 45 instructions: 37 RV32I (without `FENCE`, `ECALL`, `EBREAK`) and 8 M |
| `cg_operands` | Per arithmetic operation: sign and corner class of `rs1` × `rs2` |
| `cg_hazard` | Producer type (ALU, load, mul, div, link) × distance 1–3 × consumer operand (`rs1`, `rs2`, both) |
| `cg_double_fwd` | Two older instructions write the same register the consumer reads |
| `cg_branch` | Branch type × taken × direction, plus branch depending on the previous load |
| `cg_mem` | Size × byte offset × signedness, store followed by load to the same word |
| `cg_bus` | `gnt` delay × `rvalid` delay × read/write; redirect in the same cycle as `instr_rvalid`, with a pending request, and with neither |
| `cg_stall` | EX stalled by each cause while a producer is in WB |

**Goals:** 100% of functional bins in the plan, at least 95% line and branch coverage on `rtl/`. Each exclusion needs a written reason. If a bin cannot be hit, explain why in the plan; do not delete it.

### 6.7 Assertions

Bound with `bind`, active in every simulation:

- B1 to B3 on both ports, as assertions on the core and assumptions on the agents
- x0 always reads as zero
- `rvfi.order` increments by one, and `pc_rdata` equals the previous `pc_wdata`
- no retirement after `halted_o`
- `rv32_muldiv` holds its result under backpressure
- a flushed instruction never reaches WB

### 6.8 Injected bugs

Under `` `ifdef BUG_INJECT ``, the plusarg `+bug=N` activates one defect at run time. One build covers all of them.

| N | Defect |
|---|---|
| 1 | No forwarding from WB to `rs2` |
| 2 | WB wins over MEM when both match |
| 3 | Results written to x0 are forwarded |
| 4 | No load-use wait when the consumer is a store's data operand |
| 5 | Operands are not captured while EX stalls |
| 6 | The killed fetch is not dropped when `rvalid` arrives in the redirect cycle |
| 7 | `BLTU` compares as signed |
| 8 | `LB` at byte offset 3 is not sign-extended |
| 9 | `SH` at offset 2 drives the wrong byte enables |
| 10 | `REM` ignores the sign of the dividend |
| 11 | `INT_MIN / -1` returns 0 |
| 12 | A store is issued twice when `gnt` is delayed |
| 13 | `JALR` does not clear bit 0 of the target |

The nightly suite runs against each defect. `docs/results.md` reports, for each: detected or not, which checker caught it, how many seeds were needed, and how many instructions passed before detection. **A surviving bug is a finding about the testbench:** add the missing stimulus, checker or bin, and record what changed.

Do not change the generator to target a specific defect before recording the first honest result.

### 6.9 Formal

Wrap the core for `riscv-formal` with `isa rv32im`, `RISCV_FORMAL_ALIGNED_MEM` and `RISCV_FORMAL_ALTOPS`. ALTOPS replaces multiply and divide with simple operations that solvers can handle; the real arithmetic is covered by environment 1.

Run at least: `insn`, `reg`, `pc_fwd`, `pc_bwd`, `causal`, `unique`, `ill`, `cover`. Memory responses are unconstrained except for B1 to B3, with delays capped so the pipeline can make progress. Start at depth 15 and raise it as far as run time allows. Report the depth reached: this is a **bounded** result, not a full proof.

---

## 7. Directed tests

- `sw/directed/`: one short assembly file per topic (forwarding distances, load-use, branch flush, byte lanes, jump-and-link, traps).
- `riscv-tests`: `rv32ui` and `rv32um`. Their standard environment uses CSRs, which this core lacks, so `sw/riscv_test_env/riscv_test.h` provides `RVTEST_*` macros that only write `tohost`. Skip `fence_i`, and any misaligned-access test.

Both also run through the Spike comparison.

---

## 8. Regression and database

`scripts/regress.py` is the only entry point for regressions.

| Command | Action |
|---|---|
| `regress.py run --suite smoke\|nightly\|bugs --seeds N -j J` | Build once, run many, write `results.jsonl` |
| `regress.py load results.jsonl` | Insert into the database |
| `regress.py triage` | Group failures by signature, with one seed that reproduces each |
| `regress.py repro <run_id>` | Rerun one test with waveforms |
| `regress.py report` | Generate `docs/results.md` and a static HTML page |

Simulation never depends on the database: results go to JSONL first and are loaded afterwards.

**A run passes only if** the process exits normally, the UVM summary shows `UVM_ERROR : 0` and `UVM_FATAL : 0`, the log contains `TEST PASSED`, and the scoreboard compared more than zero instructions.

**Failure signature:** take the first error line, remove times, seeds, hex values and paths, and hash the rest. Two seeds that hit the same bug should share a signature.

### Schema

```sql
CREATE TABLE batch (
  id INT AUTO_INCREMENT PRIMARY KEY,
  git_sha CHAR(40) NOT NULL,
  dirty BOOLEAN NOT NULL,
  config VARCHAR(64) NOT NULL,          -- RTL configuration, e.g. 'mul_fast'
  tool_versions VARCHAR(255) NOT NULL,
  started_at DATETIME NOT NULL
);
CREATE TABLE failure (
  signature CHAR(16) PRIMARY KEY,       -- hash of the normalised first error
  first_line TEXT NOT NULL,
  status ENUM('open','rtl_bug','tb_bug','spec_issue','fixed') NOT NULL DEFAULT 'open',
  root_cause TEXT,
  fix_sha CHAR(40)
);
CREATE TABLE run (
  id INT AUTO_INCREMENT PRIMARY KEY,
  batch_id INT NOT NULL,
  test VARCHAR(64) NOT NULL,
  seed INT UNSIGNED NOT NULL,
  bug_id SMALLINT NOT NULL DEFAULT 0,   -- 0 = clean RTL, N = injected bug N
  status ENUM('pass','fail','timeout','crash') NOT NULL,
  signature CHAR(16),
  cycles BIGINT UNSIGNED,
  instret BIGINT UNSIGNED,
  wall_s FLOAT,
  log_path VARCHAR(255),
  UNIQUE KEY uq_run (batch_id, test, seed, bug_id),
  FOREIGN KEY (batch_id) REFERENCES batch(id),
  FOREIGN KEY (signature) REFERENCES failure(signature)
);
CREATE TABLE cover_bin (
  batch_id INT NOT NULL,
  bin VARCHAR(191) NOT NULL,            -- covergroup.coverpoint.bin
  hits BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (batch_id, bin),
  FOREIGN KEY (batch_id) REFERENCES batch(id)
);
CREATE TABLE perf (
  run_id INT NOT NULL,
  marker SMALLINT NOT NULL,             -- region id from the slti marker
  cycles BIGINT UNSIGNED NOT NULL,
  instret BIGINT UNSIGNED NOT NULL,
  PRIMARY KEY (run_id, marker),
  FOREIGN KEY (run_id) REFERENCES run(id)
);
```

### Queries the report must include

```sql
-- Bins no seed has hit in the latest batch
SELECT bin FROM cover_bin
WHERE hits = 0 AND batch_id = (SELECT MAX(id) FROM batch) ORDER BY bin;

-- Open failures, most frequent first, with a seed that reproduces each one
SELECT f.signature, f.first_line, COUNT(*) AS hits, MIN(r.seed) AS repro_seed
FROM run r JOIN failure f USING (signature)
WHERE f.status = 'open' GROUP BY f.signature, f.first_line ORDER BY hits DESC;

-- CPI per region and RTL configuration
SELECT b.config, p.marker, SUM(p.cycles) / SUM(p.instret) AS cpi
FROM perf p JOIN run r ON r.id = p.run_id JOIN batch b ON b.id = r.batch_id
WHERE r.status = 'pass' AND r.bug_id = 0 GROUP BY b.config, p.marker;

-- Injected bugs that every run missed
SELECT bug_id FROM run WHERE bug_id > 0
GROUP BY bug_id HAVING SUM(status = 'fail') = 0;
```

Failures from injected bugs are stored with `bug_id > 0`; `triage` must exclude them.

---

## 9. LLM workload

### 9.1 Model

`stories260K` from `karpathy/tinyllamas`: dim 64, 5 layers, 8 heads, 4 key/value heads, FFN hidden size 172, vocabulary 512. One token costs 259,328 int8 multiply-accumulates in matrix-vector products. Limit the context to 256 tokens.

### 9.2 Engine

One C source, `sw/llm/`, built for the host and for the target.

- Weights: int8, one float scale per row. Activations: quantized per vector at run time.
- KV cache: int8, one scale per head and position.
- Everything else is float32 through GCC's soft-float library.
- Implement `exp` and `sqrt` in the engine. Do not call libm, because its results differ between platforms.
- Compile both builds with `-ffp-contract=off`, so the host does not fuse operations.
- Greedy decoding, fixed prompt token ids, text printed over the UART.
- At the end, print an FNV-1a hash of every logit of every step.

**Do not reuse `runq.c` from llama2.c.** Its kernel steps through each row in groups of 64 and drops the remainder, so with a 172-wide layer it would ignore 44 values per row. Write `export_model.py` with per-row scales instead.

### 9.3 Acceptance chain

1. **Quality:** the int8 host build against float `run.c`. Report the top-1 token agreement over 256 positions and both texts.
2. **Exactness:** the host, Spike and RTL hashes must be **identical**. Any difference is a bug.
3. **Lockstep:** the first 100,000 instructions of the LLM also run in the UVM environment with random bus delays.

The full run uses `dv/perf/`, a plain SystemVerilog harness with no UVM and no coverage.

### 9.4 Sizing

Measured with a proxy engine: same layer shapes and operations as above, random weights, `-O2`.

| Quantity | Value |
|---|---|
| Code / static data (weights and 256-token KV cache included) | 11 KB / 415 KB |
| Instructions per token at position 0 / 63 / 127 | 5.9 M / 11.4 M / 17.0 M |
| of which matrix-vector kernels | 1.84 M, constant |
| Host, Spike and RTL hashes | identical (RTL checked on PicoRV32, 16 tokens) |
| RTL simulation speed, PicoRV32, one thread | about 3.3 M cycles/s |

At an assumed CPI of 1.4 and the same simulation speed, a 64-token story takes about 4 minutes. Measure again on the real core.

The kernels are only 31% of the work at position 0 and 11% at position 127. **Soft-float dominates**, so that is where optimization pays first.

### 9.5 Performance experiments

Each is a `config` in the database. Write the expected gain before measuring, then explain the difference.

1. `FAST_MUL` 0 vs 1.
2. Predict not taken vs backward-taken/forward-not-taken. Inner loops are backward branches, taken almost every time.
3. Soft-float softmax vs a fixed-point version with a lookup table for `exp`. This changes the results, so step 1 of the acceptance chain must be repeated.

---

## 10. Phases and acceptance

**Phase 0. Bring-up**
- [ ] `scripts/setup.sh` works on a clean Ubuntu 24.04 container and on the owner's Arch machine
- [ ] A UVM hello-world with one `randomize()` and one covergroup builds and runs
- [ ] CI runs lint and that test

**Phase 1. `rv32_muldiv` and environment 1** — first version worth showing
- [ ] The M section of `docs/vplan.md` is written before the testbench
- [ ] 20 seeds pass, with 100% of the planned bins
- [ ] Defects 10 and 11 are detected
- [ ] `regress.py run`, `load` and `report` work end to end with the database

**Phase 2. Core with RVFI**
- [ ] Lint clean; directed tests, `rv32ui` and `rv32um` pass with zero-wait memory
- [ ] The trace comparison with Spike passes on all of them
- [ ] A directed test confirms the 2-cycle taken-branch and 1-cycle load-use costs

**Phase 3. Environment 2**
- [ ] 200 seeds of random programs pass across all delay profiles
- [ ] Coverage goals of section 6.6 are met, or each gap is explained
- [ ] The injected-bug table is complete, including the first result before any fix

**Phase 4. LLM**
- [ ] The acceptance chain of section 9.3 passes
- [ ] `docs/results.md` shows the generated text, cycles per token, CPI per region, and experiments 1 and 2

**Phase 5. Formal**
- [ ] All listed checks pass, with the reached depth reported

**README, last.** One page: what it is, one diagram, the injected-bug table, coverage numbers, the best bug found, how to run it in three commands, known limitations, credits, and a plain statement of which parts were written with AI assistance.

---

## 11. Optional extensions

Start these only after phase 4.

**E1. `vdot4`, a dot-product instruction.** `vdot4 rd, rs1, rs2` computes the sum of four signed 8×8-bit products: opcode custom-0 (`0001011`), R-type, `funct3 = 0`, `funct7 = 0`. The idea is the same as Intel's VNNI: move the inner loop of a neural network into one instruction.

With a stand-in instruction and a 4× unrolled loop, kernel instructions fell from 1.84 M to 0.41 M per token, but the whole token only improved 1.5× at position 0 and 2.1× at position 127, because soft-float remains. Do experiment 3 first. Verification: a new row in the plan, a block test, a Spike extension loaded with `--extlib`, and the generator emitting it.

**E2. A model trained with brain.** Train brain's calculator GPT with 2 layers and width 64 (about 105,000 parameters) through its `gpt2 train` command, export the safetensors file, and run it on the core. It needs LayerNorm, GELU, biases and learned position embeddings in the engine. Its answers are arithmetic, so the test checks itself.

---

## 12. Evidence status

| Claim | Status |
|---|---|
| UVM with constraints, factory overrides, cross coverage and SVA runs on Verilator 5.054 | Tested with a 300-item divider testbench |
| That testbench detects injected defect 10 | Tested: 20 of 300 items failed |
| An RVFI core can be compared with Spike's log line by line | Tested: 300,000 instructions of PicoRV32, no mismatch |
| UART address, `slti` marker and `tohost` behave as described in Spike | Tested |
| Database schema and queries | Tested on MariaDB 10.11 |
| Coverage merge with Verilator built from source | Tested: three seeds merged, UVM library excluded |
| Microarchitecture of section 5 | Design only, not implemented |
| `riscv-formal` configuration for this core | Not tested |
| Brain training command and export (E2) | Read from its source, not run |
| Int8 accuracy on the real `stories260K` weights | Not tested; the proxy used random weights |
