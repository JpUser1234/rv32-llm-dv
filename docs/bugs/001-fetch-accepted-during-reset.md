# 001: instruction fetch from an unmapped address before reset is released

| | |
|---|---|
| Found by | `scripts/regress.py run --test rv32ui/simple --seeds 20` |
| Seed | 2; seeds 5, 6, 8, 10, 11, 13, 19 and 20 of 1 to 20 fail the same way |
| Test, configuration | `rv32ui/simple`, `mul_fast`. With these seeds every test fails, on both configurations, with and without `+delay` |
| Git sha | none: working tree before the first commit |
| Kind | testbench (`dv/perf/tb_perf.sv`) |
| Status | fixed in the working tree |

## Symptom

```
ERROR: instruction fetch from unmapped address 7afde6fb
RESULT cycles=0 instret=0 compared=0
TEST FAILED: instruction fetch from unmapped address 7afde6fb
```

`cycles=0`: the run stops before reset is released. The address changes with
the seed and is the same for every test run with that seed. The smoke suite
had passed because it used seed 1 only.

## Reproduce

On the harness before the fix:

```sh
scripts/regress.py run --test rv32ui/simple --seed 2
```

## Waveform window

0 ns to 5 ns; the first rising clock edge is at 5 ns.

Signals: `tb_perf.rst_n`, `tb_perf.instr_req`, `tb_perf.instr_gnt`,
`tb_perf.instr_addr`, `tb_perf.dut.u_fetch.pend_q`,
`tb_perf.dut.u_fetch.pend_addr_q`.

## First wrong cycle

The first rising edge, at 5 ns, while `rst_n` is 0:

| Signal | Value |
|---|---|
| `rst_n` | 0 |
| `instr_req` | 1 |
| `instr_gnt` | 1 |
| `instr_addr` | `0x7afde6fb` |
| `u_fetch.pend_q` | 1 |
| `u_fetch.pend_addr_q` | `0x7afde6fb` |

## Root cause

## Lesson
