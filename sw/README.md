# sw/

Programs that run on the core and on Spike (ARCHITECTURE.md 5.2 and 7).
`make sw` builds every test program into `build/sw/`, with its Spike trace.

| Directory | Contents | Status |
|---|---|---|
| `common/` | `link.ld`: 1 MiB of RAM at `0x8000_0000`, `tohost` in its own section; `crt0.S` and the C runtime come with phase 4 | linker script in use |
| `directed/` | one short assembly file per topic: forwarding distances, load-use, branch flush, byte lanes, jump-and-link, traps (13 variants), UART, pipeline costs | passing |
| `riscv_test_env/` | `riscv_test.h`: `RVTEST_*` macros without CSRs, for `rv32ui` and `rv32um` from `third_party/riscv-tests` | passing |
| `llm/` | int8 inference engine for `stories260K`, host and target builds (section 9) | phase 4, not started |

Conventions for every program:

- execution starts at `0x8000_0000`; registers are cleared first (the register file has no reset)
- storing `1` to `tohost` means pass, `(n << 1) | 1` means failure in check `n`
- `slti x0, x0, <id>` marks the start of performance region `<id>`
- byte stores to `0x1000_0000` print on the UART
