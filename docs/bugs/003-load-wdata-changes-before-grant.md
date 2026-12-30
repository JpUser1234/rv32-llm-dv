# 003: a load's write data changes while it waits for its grant

| | |
|---|---|
| Found by | `scripts/regress.py run --suite llm --test llm/lockstep --seeds 20 --delay 3` |
| Seed | 1. With `--delay 3`, 14 of seeds 1 to 20 fail on `mul_fast` and 13 on `mul_iter`; with `--delay 8`, 11 of 20 on each |
| Test, configuration | `llm/lockstep`, `mul_fast`, `+delay=3` |
| Git sha | none: working tree after 59680bb |
| Kind | RTL (`rtl/rv32_core.sv`) |
| Status | fixed in the working tree; the same 80 runs pass after the fix |

## Symptom

```
[1531495000] %Error: rv32_core_sva.sv:54: Assertion failed in tb_perf.dut.u_core_sva.a_b1_data: B1: data request changed before its grant
```

The run stops at the assertion. The smoke suite with delays (`--delay 3`,
10 seeds, and `--delay 8`, 5 seeds, on both configurations) had passed.

## Reproduce

On the RTL before the fix, the simulator command at the top of the run's log:

```sh
build/sim/mul_fast/sim +hex=build/sw/llm/lockstep.hex +tohost=80049080 \
  +verilator+seed+1 +verilator+rand+reset+2 +trace=build/sw/llm/lockstep.trace \
  +stack_limit=80068940 +max_instr=100000 +delay=3
```

## Waveform window

Harness cycles 153,136 to 153,145 (simulation time 1,531,405 ns to
1,531,495 ns; cycle N starts at the clock edge at 10 N + 45 ns).

Signals: `tb_perf.data_req`, `data_gnt`, `data_we`, `data_addr`,
`data_wdata`, `data_rvalid`, `tb_perf.dut.ex_pc_q`, `ex_insn_q`, `ex_rs2_q`,
`fwd_wb_rs2`, `rs2_fwd`, `wb_valid_q`, `wb_rd_q`, `wb_wdata_q`.

The values below come from a debug build of the harness that printed these
signals every cycle (not in the repository); an FST dump (`make sim WAVES=1`,
`+waves=<file>`) shows the same.

## First wrong cycle

Cycle 153,144. The request is pending since cycle 153,143, and `data_wdata`
changes before the grant. The assertion reports it at the clock edge that ends
the cycle (1,531,495 ns).

| Signal | Cycle 153,143 | Cycle 153,144 |
|---|---|---|
| `data_req`, `data_gnt` | 1, 0 | 1, 0 |
| `data_we`, `data_addr` | 0, `800ffef4` | 0, `800ffef4` |
| `data_wdata` | `8000b5d8` | `403504f3` |
| `data_rvalid` | 1 | 0 |
| `ex_pc_q`, `ex_insn_q` | `80000424`, `01412a83` (`lw s5, 20(sp)`) | same |
| `ex_rs2_q`, `fwd_wb_rs2` | x20, 0 | x20, 1 |
| `wb_valid_q`, `wb_rd_q`, `wb_wdata_q` | 0, x19, `41000000` | 1, x20, `403504f3` |

## Root cause

## Lesson
