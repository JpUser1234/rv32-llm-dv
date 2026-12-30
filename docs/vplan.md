# Verification plan

Each row is one feature: where the specification defines it, how it is
stimulated, what checks it, which coverage bins show it was exercised, and
its status. Section numbers refer to [ARCHITECTURE.md](../ARCHITECTURE.md).

Status words: **pass** (run and passing, with the command that shows it),
**planned** (no stimulus or checker yet), **partial** (exercised, but the
listed coverage is not measured yet).

Commands:

- smoke: `scripts/regress.py run --suite smoke` (zero-wait memory, both configurations)
- delays: `scripts/regress.py run --suite smoke --delay N --seeds S` (random grant and response delays in the perf harness; the specification's perf harness is zero-wait only, and the owner decided on 2026-12-29 to keep this option)
- bugs: `scripts/regress.py run --suite bugs`
- llm: `make llm` (host and Spike) and `scripts/regress.py run --suite llm [--test llm/full] [--delay N --seeds S]` (RTL)

Functional coverage is not collected yet: the coverage bins below are the
plan for environment 2 (phase 3). Until then, "partial" means that the
directed stimulus exists and passes, but nothing measures which bins it hit.

## M unit: `rv32_muldiv` (environment 1, phase 1)

Written before the testbench, as phase 1 requires. The reference model is
written from the RISC-V M specification, not from the RTL (AGENTS.md rule 3).

| ID | Feature | Spec | Stimulus | Checker | Coverage bins | Status |
|---|---|---|---|---|---|---|
| M-1 | `MUL`, `MULH`, `MULHSU`, `MULHU` results | 5.5 | random operands, biased to the corner values 0, 1, -1, `INT_MIN`, `INT_MAX` | scoreboard against a 64-bit reference product | op × operand class of a × operand class of b | planned; `rv32um` mul tests pass on the core (smoke) |
| M-2 | `DIV`, `DIVU`, `REM`, `REMU` results | 5.5 | as M-1, plus divisors 0 and -1 | scoreboard | op × divisor class (0, 1, -1, positive, negative) × dividend sign | planned; `rv32um` div tests pass on the core (smoke) |
| M-3 | division by zero: all ones (quotient), dividend (remainder) | 5.5 | directed and random divisor 0 | scoreboard | op × dividend class with divisor 0 | planned |
| M-4 | `INT_MIN / -1` = `INT_MIN`, remainder 0 | 5.5 | directed | scoreboard | `DIV` and `REM` with this pair | planned |
| M-5 | result stable while `rsp_valid_o && !rsp_ready_i` | 5.5 | random `rsp_ready_i` backpressure, 0 to 8 cycles | SVA `a_rsp_hold` | backpressure length 0, 1, 2 to 8 | planned (assertion written, bound in every simulation) |
| M-6 | one operation at a time; no response without a request | 5.5 | back-to-back requests, request in the cycle after a response | SVA `a_one_at_a_time`, `a_rsp_only_when_busy` | gap between requests 0, 1, more | planned (assertions written) |
| M-7 | both configurations: `FAST_MUL` 1 and 0 | 5.5 | the whole environment run per configuration | as above | per configuration | planned; smoke runs the core in both |
| M-8 | defects 10 and 11 detected | 6.8 | `+bug=10`, `+bug=11` | scoreboard | — | planned for environment 1; the core suite detects both (bugs) |

## Core: `rv32_core` (phase 2 directed, phase 3 random)

| ID | Feature | Spec | Stimulus | Checker | Coverage bins (phase 3) | Status |
|---|---|---|---|---|---|---|
| C-1 | RV32I and M results | 5, 6.4 | `rv32ui` (fence_i and ma_data skipped, section 7), `rv32um` | Spike trace, every retirement | opcode × rd = x0 or not | pass (smoke) |
| C-2 | forwarding from MEM and WB, distances 1 to 4, MEM wins, never from x0 | 5.4 | `sw/directed/fwd_distance.S` | Spike trace and self-checks | distance (1, 2, 3, 4+) × operand (rs1, rs2) × producer (ALU, M, load) | partial: pass (smoke) |
| C-3 | load-use: one bubble, for every kind of consumer | 5.4 | `load_use.S`, `perf_costs.S` region 6 | Spike trace, self-checks, region stall count | consumer kind (ALU, store data, store address, load address, branch, jump, M) | partial: pass (smoke) |
| C-4 | operand capture while EX stalls | 5.4 | `fwd_distance.S` checks 25 and 26 | Spike trace | stall cause (load-use, M unit, gnt) × producer in WB | partial: pass (smoke, delays) |
| C-5 | branches: predict not taken, resolve in EX, flush IF and ID | 5.4 | `branch_flush.S`, `perf_costs.S` regions 2 and 5 | Spike trace, self-checks | condition × taken × direction | partial: pass (smoke) |
| C-6 | `JAL`, `JALR`: link value, target, bit 0 of the `JALR` target cleared | 5.4 | `jump_link.S`, `perf_costs.S` regions 3 and 4 | Spike trace, self-checks | rd = x0 or not × rd = rs1 or not | partial: pass (smoke) |
| C-7 | byte enables, store lanes, load sign and zero extension | 5.4, 5.6 | `byte_lanes.S`, `rv32ui` loads and stores | Spike trace (address, mask, data lanes) | size × offset × signedness | partial: pass (smoke) |
| C-8 | traps: illegal (zero word, bad funct7, CSR, `FENCE.I`), `ECALL`, `EBREAK`, misaligned load, store, `JAL`, branch and `JALR` targets | 5.6 | `traps.S`, 13 variants | harness: trap at `+expect_trap_pc`, nothing younger retires, no data request for the trapping instruction; SVA `a_rvfi_trap`, `a_no_retire_after_halt` | trap cause | partial: pass (smoke) |
| C-9 | a wrong-path instruction never executes or traps | 5.4, 5.6 | `traps.S` prologue, `branch_flush.S` | SVA `a_rvfi_pc`, harness trap check | — | pass (smoke) |
| C-10 | bus rules B1 to B3 on both ports | 5.3 | zero-wait memory; random delays of 0 to 8 cycles; the language model's first 100,000 instructions with delays (L-6) | SVA `a_b1_*`, `a_b2_*`, `a_b3_*` | grant delay × response delay, per port | partial: pass (smoke, delays 3 and 8, llm). The directed tests missed [bug 003](bugs/003-load-wdata-changes-before-grant.md), a B1 violation; L-6 found it |
| C-11 | redirect with a fetch pending or outstanding (`kill`) | 5.4 | random delays | Spike trace, SVA `a_rvfi_pc` | redirect while pending / outstanding / response in the redirect cycle | partial: pass (delays); not measured |
| C-12 | RVFI: `order` increments, `pc_rdata` = previous `pc_wdata`, nothing retires after `halted_o` | 5.7, 6.7 | every test | SVA `a_rvfi_order`, `a_rvfi_pc`, `a_no_retire_after_halt` | — | pass (smoke) |
| C-13 | UART at `0x1000_0000`, `tohost` protocol | 5.2 | `uart.S`, every test | harness output check, Spike trace | — | pass (smoke) |
| C-14 | costs with zero-wait memory: taken branch 2 cycles, load-use 1 | 5.4, 10 | `perf_costs.S` | `regress.py`: stalls per region | — | pass (smoke) |
| C-15 | random programs against Spike under every delay profile | 6.3 to 6.5 | random program generator | Spike trace, scoreboards | section 6.6 | planned (phase 3) |
| C-16 | injected defects 1 to 13 detected | 6.8 | `+bug=N` | all of the above | — | first result on the directed suite only, in the next section; the phase 3 table uses the nightly suite |
| C-17 | every write on the D-port matches exactly one retired store, in order, and the reverse (duplicated and wrong-path stores) | 6.3 | every test; random delays | store scoreboard in the perf harness (`dv/perf/tb_perf.sv`) | — | pass (smoke, delays 3 and 8, llm); in environment 2 it becomes `store_scoreboard` |

## Injected defects against the directed suite

This is not the table that section 6.8 asks for, which comes from the nightly
random suite in phase 3. It records what the directed tests and riscv-tests
detect, measured with `scripts/regress.py run --suite bugs`.

| Memory | Defects detected | Missed |
|---|---|---|
| zero-wait, seed 1 | 1 to 11 and 13 | 12: it needs a late `gnt`, which zero-wait memory never gives |
| `--delay 3`, seeds 1 to 5, before the store scoreboard (first result) | all 13; 12 only by `uart.S`, because a second store of the same value to RAM changes nothing | — |
| `--delay 3`, seeds 1 to 5, with the store scoreboard (C-17) | all 13; 12 by the store scoreboard in 70 of 345 runs | — |

On the first zero-wait run, defect 4 was detected only by `rv32ui/ld_st`. The
store-data case of `load_use.S` missed it because the register already held
the loaded value. `load_use.S` and `fwd_distance.S` were then changed so that
every consumer register holds a different value before its producer runs.

## Language model (phase 4)

Section 9 of the specification; results and numbers in
[results.md](results.md). The programs come from one engine source,
`sw/llm/llm.c`, built for the host and for the core.

| ID | Feature | Spec | Stimulus | Checker | Status |
|---|---|---|---|---|---|
| L-1 | model image: int8 weights with one scale per row, RoPE tables, vocabulary | 9.1, 9.2 | `scripts/export_model.py` on the pinned stories260K | `make llm-unit` reads the float checkpoint on its own and checks every int8 weight against it (within half a step of its row's scale), the RMS weights (exact) and the RoPE tables (error below 1e-7) | pass |
| L-2 | engine arithmetic: `exp`, `sqrt`, quantization, matrix-vector product, FNV-1a, argmax, text decoding | 9.2 | `sw/llm/test_llm.c` | bounds against libm in double precision, published FNV-1a vectors, exact cases | pass (`make llm-unit`) |
| L-3 | quality: int8 host build against float `run.c`, top-1 agreement over 256 positions and both texts | 9.3 (1) | `make llm-quality` | `scripts/llm_quality.py`: the prompt ids equal `run.c`'s encoder, the float harness prints `run.c`'s own text, then the teacher-forced agreement | pass: 253/256 = 98.8% (the specification sets no threshold) |
| L-4 | exactness, host = Spike | 9.3 (2) | 8 and 256 positions | `make llm-exact`: text and hash byte for byte | pass |
| L-5 | exactness, RTL = host | 9.3 (2) | `llm/short` (8 positions) and `llm/full` (256) | regress.py: the UART output, hash line included, equals the host build's byte for byte | pass: short on both configurations with zero-wait memory and delays of up to 3 and 8 cycles; full on both configurations with zero-wait memory |
| L-6 | lockstep: the first 100,000 instructions with random bus delays | 9.3 (3) | `llm/lockstep`, `--delay 3` and `--delay 8`, 20 seeds each | Spike trace at every retirement (`+max_instr`), store scoreboard, SVA | pass, 80/80 (after the fix of [bug 003](bugs/003-load-wdata-changes-before-grant.md)). Deviation: run in the perf harness, because environment 2 does not exist yet; to be repeated there |
| L-7 | memory: the program fits in RAM, the stack never reaches the data | 5.2 | every `llm/*` run | `+stack_limit` at the end of the data (`_end`) | pass: 320 bytes of stack used |
| L-8 | performance: cycles per token, CPI per region, the zero-wait cost model | 9.4 | `llm/full` | `make llm-report` | measured; the cost model explains every cycle but 6 |
| L-9 | experiment 1, `FAST_MUL` 0 against 1 | 9.5 | `llm/full` on both configurations | prediction written before the runs, from Spike's MUL count | done: the difference matches the prediction to the cycle |
| L-10 | experiment 2, backward taken / forward not taken | 9.5 | — | — | not done: needs the predictor in the RTL |

## Formal (phase 5)

| ID | Check | Spec | Status |
|---|---|---|---|
| F-1 | riscv-formal `insn`, `reg`, `pc_fwd`, `pc_bwd`, `causal`, `unique`, `ill`, `cover`, with `RISCV_FORMAL_ALIGNED_MEM` and `RISCV_FORMAL_ALTOPS` | 6.9 | planned |
