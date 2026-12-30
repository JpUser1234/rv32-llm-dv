# rv32-llm-dv

A small RV32IM processor, verified with UVM, that is meant to run a tiny
language model. The processor is deliberately simple; the verification
around it is the point.

- Specification: [ARCHITECTURE.md](ARCHITECTURE.md)
- Rules for coding agents: [AGENTS.md](AGENTS.md)
- Verification plan: [docs/vplan.md](docs/vplan.md)
- Bugs found so far: [docs/bugs/](docs/bugs/)

> **Work in progress.** This is an interim README. The final one-page README
> is the last item of the plan (ARCHITECTURE.md 10).

## The core

- RV32IM, machine mode only: no compressed instructions, CSRs, interrupts or caches
- 5-stage in-order pipeline (IF, ID, EX, MEM, WB) with a local valid/ready handshake per stage
- forwarding from MEM and WB, one bubble for a load-use pair, branches predicted not taken and resolved in EX
- instruction and data ports with a req/gnt/rvalid handshake (OBI subset)
- M unit with a valid/ready interface: single-cycle registered multiply (`FAST_MUL=1`) or radix-2 iterative (`FAST_MUL=0`), radix-2 restoring divide
- illegal instructions, misaligned accesses and targets, `ECALL` and `EBREAK` halt the core
- RVFI retirement port for the testbench and for formal checks

## Status

| Phase (ARCHITECTURE.md 10) | State |
|---|---|
| 0. Bring-up | `scripts/setup.sh`, CI workflow and UVM hello-world written. The hello-world and lint pass locally. Not yet run: CI, and setup on a clean Ubuntu 24.04 container and on Arch |
| 1. M unit and UVM environment 1, database | not started. The `rv32_muldiv` RTL exists; the verification plan section for it is written |
| 2. Core with RVFI | lint clean in 6 configurations; directed tests, `rv32ui` and `rv32um` pass with zero-wait memory, compared with Spike at every retirement, on both multiplier configurations; the costs of a taken branch (2 cycles) and a load-use pair (1 cycle) are measured by a directed test |
| 3. UVM environment 2 | not started. Until then, the perf harness has an optional random-delay memory (`--delay`), and the smoke suite passes with it |
| 4. Language model | not started |
| 5. Formal | not started |

## Running it

Linux (Ubuntu 24.04 or Arch), Python 3.10 or later.

```sh
scripts/setup.sh --deps                    # Verilator, Spike and the cross-compiler; installs into .tools/
make lint                                  # verilator --lint-only -Wall on rtl/
scripts/regress.py run --suite smoke       # every test on both configurations, against Spike
```

Then `scripts/regress.py triage` groups failures, and
`scripts/regress.py repro <run_id>` reruns one with a waveform. `make help`
lists the other targets.

## Layout

```
rtl/        the core: one module per file, rtl.f lists them
dv/         verification: assertions, perf harness, UVM environments (see dv/README.md)
sw/         test programs, linker script, riscv-tests environment (see sw/README.md)
scripts/    setup.sh, regress.py, spike2trace.py
docs/       verification plan, bug reports
third_party/  uvm-verilator, riscv-tests, riscv-formal, as pinned submodules
```

## Credits and AI assistance

Third-party code and tools are listed in [NOTICE.md](NOTICE.md).

The code in this initial version (RTL, harness, assertions, scripts and
tests) was written by an AI coding assistant, Claude Code, following
ARCHITECTURE.md, and checked with the commands above.

## License

MIT, see [LICENSE](LICENSE). Third-party components keep their own licenses
(see [NOTICE.md](NOTICE.md)).
