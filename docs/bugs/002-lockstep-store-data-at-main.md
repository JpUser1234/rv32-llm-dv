# 002: lockstep store-data mismatch in the model's first function call

| | |
|---|---|
| Found by | `scripts/regress.py run --suite llm` (`llm/lockstep`, zero-wait memory) |
| Seed | 1; seeds 2 and 3 fail the same way, with other data |
| Test, configuration | `llm/lockstep`, `mul_fast` and `mul_iter` |
| Git sha | none: working tree after 59680bb |
| Kind | software (`sw/common/crt0.S`) |
| Status | fixed in the working tree |

## Symptom

```
ERROR: trace mismatch (store data) at instruction 6268, cycle 9407
  expected  800003d0 0e812423 0 00000000 S4 800ffff8 00000000
  retired   pc 800003d0 insn 0e812423 rd x0=00000000 rmask 0000 wmask 1111 addr 800ffff8 wdata 48881001 trap 0
```

`0e812423` is `sw s0, 232(sp)`, early in `main`. The retired data changes with
the seed (seed 2: `1fd613fb`, seed 3: `548d1ab6`); instruction, address and
cycle do not, and both configurations fail the same way.

The check had passed before the KV cache moved from `.bss` to `.noinit`: until
then, the first 100,000 instructions all ran in the loop that clears `.bss`,
so the comparison never reached `main`.

## Reproduce

On the working tree before the fix, the simulator command at the top of the
run's log:

```sh
build/sim/mul_fast/sim +hex=build/sw/llm/lockstep.hex +tohost=$(cat build/sw/llm/lockstep.tohost) \
  +verilator+seed+1 +verilator+rand+reset+2 +trace=build/sw/llm/lockstep.trace \
  $(cat build/sw/llm/lockstep.plusargs)
```

## Waveform window

Harness cycles 9,400 to 9,407 (simulation time 94,045 ns to 94,115 ns; cycle N
starts at the clock edge at 10 N + 45 ns).

Signals: `tb_perf.rvfi`, `tb_perf.data_req`, `data_gnt`, `data_we`,
`data_addr`, `data_wdata`.

## First wrong cycle

Cycle 9,407: the store retires with data `48881001`, where Spike stores
`00000000`. This is where the trace comparison fails. The write itself is on
the D-port a little earlier; that cycle was not measured.

## Root cause

## Lesson
