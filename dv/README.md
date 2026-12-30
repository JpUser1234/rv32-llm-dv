# dv/

Verification, as planned in ARCHITECTURE.md 6 and [docs/vplan.md](../docs/vplan.md).

| Directory | Contents | Status |
|---|---|---|
| `common/` | shared UVM pieces; `coverage.vlt` keeps the UVM library out of coverage; `uvm_hello.sv` is the phase 0 bring-up test (`make uvm-hello`) | hello-world runs |
| `block_muldiv/` | UVM environment 1, for `rv32_muldiv` (section 6.2) | phase 1, not started |
| `core/sva/` | assertions bound to the core and the M unit in every simulation (section 6.7) | written, active |
| `core/agents/`, `core/env/`, `core/gen/`, `core/tests/` | UVM environment 2: memory and RVFI agents, scoreboards, coverage, random program generator (sections 6.3 to 6.6) | phase 3, not started |
| `formal/` | riscv-formal wrapper and `checks.cfg` (section 6.9) | phase 5, not started |
| `perf/` | `tb_perf.sv`, a plain SystemVerilog harness: zero-wait memory by default, optional random delays, Spike trace comparison (the whole program, or its first instructions with `+max_instr`), store scoreboard, UART output to a file, stack limit, performance regions and instruction mix; the header lists every plusarg | in use: `scripts/regress.py` (smoke, bugs, llm) |

The checkers do not share logic with the design (AGENTS.md rule 3): the
reference is Spike's trace, and the assertions state the bus and retirement
rules of the specification, not RTL expressions.
