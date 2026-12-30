# rv32-llm-dv

A small RV32IM processor, verified with UVM, that is meant to run a tiny
language model. The processor is deliberately simple; the verification
around it is the point.

- Specification: [ARCHITECTURE.md](ARCHITECTURE.md)
- Rules for coding agents: [AGENTS.md](AGENTS.md)
- Verification plan: [docs/vplan.md](docs/vplan.md)
- Results, including the language model's text and cycle counts: [docs/results.md](docs/results.md)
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
| 0. Bring-up | `scripts/setup.sh`, CI workflow and UVM hello-world. CI passes on GitHub's Ubuntu 24.04 runner, where `setup.sh` builds everything from scratch. Not yet run: setup on Arch |
| 1. M unit and UVM environment 1, database | not started. The `rv32_muldiv` RTL exists; the verification plan section for it is written |
| 2. Core with RVFI | lint clean in 6 configurations; directed tests, `rv32ui` and `rv32um` pass with zero-wait memory, compared with Spike at every retirement, on both multiplier configurations; the costs of a taken branch (2 cycles) and a load-use pair (1 cycle) are measured by a directed test |
| 3. UVM environment 2 | not started. Until then, the perf harness has an optional random-delay memory (`--delay`), and the smoke suite passes with it |
| 4. Language model | stories260K runs on the core: the generated text and its logit hash are identical on the host, Spike and the RTL for 256 tokens, on both multiplier configurations. Top-1 agreement with float `run.c` is 253/256. The first 100,000 instructions match Spike with random bus delays (80 runs), in the perf harness instead of the UVM environment, which does not exist yet. Experiment 1 done, experiment 2 not. See [docs/results.md](docs/results.md) |
| 5. Formal | not started |

## Running it

Linux (Ubuntu 24.04 or Arch), Python 3.10 or later.

```sh
scripts/setup.sh --deps                    # Verilator, Spike, the cross-compiler and the model, into .tools/
make lint                                  # verilator --lint-only -Wall on rtl/
scripts/regress.py run --suite smoke       # every test on both configurations, against Spike
```

The language model:

```sh
make llm                                   # engine unit tests, quality against run.c, host = Spike
scripts/regress.py run --suite llm         # on the RTL: 8 tokens, and the first 100,000 instructions against Spike
scripts/regress.py run --suite llm --test llm/full   # the whole 256-token story: 1 to 2 hours per configuration
```

Then `scripts/regress.py triage` groups failures, and
`scripts/regress.py repro <run_id>` reruns one with a waveform. `make help`
lists the other targets.

## Layout

```
rtl/        the core: one module per file, rtl.f lists them
dv/         verification: assertions, perf harness, UVM environments (see dv/README.md)
sw/         test programs, linker script, riscv-tests environment (see sw/README.md)
scripts/    setup.sh, regress.py, spike2trace.py, the model's exporter and reports
docs/       verification plan, results, bug reports
third_party/  uvm-verilator, riscv-tests, riscv-formal, llama2.c, as pinned submodules
```

## Credits and AI assistance

Third-party code and tools are listed in [NOTICE.md](NOTICE.md).

The code so far (RTL, harness, assertions, scripts, tests and the language
model engine) was written by an AI coding assistant, Claude Code, following
ARCHITECTURE.md, and checked with the commands above.

## License

MIT, see [LICENSE](LICENSE). Third-party components keep their own licenses
(see [NOTICE.md](NOTICE.md)).
