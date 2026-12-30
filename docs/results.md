# Results

Phase 4 (ARCHITECTURE.md 9 and 10): stories260K on the core. Every number on
this page comes from a command in this repository, named next to it. They
were produced on one machine (WSL Ubuntu, one simulator thread per run) with
`riscv64-unknown-elf-gcc` 14.2.0, Verilator 5.054 and the pinned Spike.
Instruction and cycle counts depend on the compiler version; the text and the
hash do not.

## Acceptance chain (ARCHITECTURE.md 9.3)

| Step | Result | Command |
|---|---|---|
| 1. Quality | top-1 agreement with float `run.c` **253/256 = 98.8%**; the argmax differs at positions 114, 182 and 235 | `make llm-quality` |
| 2. Exactness | host, Spike and RTL print the **same text and hash**: `fnv1a 8c998c9c` for 256 positions (RTL: both configurations), `fnv1a 1d2bfab4` for 8 positions (RTL: both configurations, zero-wait memory and random delays) | `make llm-exact`; `scripts/regress.py run --suite llm [--test llm/full]` |
| 3. Lockstep | the first 100,000 instructions match Spike at every retirement with random bus delays: 80/80 runs (20 seeds × delays of up to 3 and up to 8 cycles × both configurations) | `scripts/regress.py run --suite llm --test llm/lockstep --seeds 20 --delay 3` (and `--delay 8`) |

**Deviation in step 3.** The specification runs the lockstep prefix in the
UVM environment of phase 3, which does not exist yet. It runs instead in the
perf harness, with its random-delay memory, the Spike trace comparison, the
store scoreboard and the core's assertions. It has to be repeated in
environment 2 once that exists.

**No pass mark for step 1.** The specification asks for the agreement to be
reported, not for a threshold; whether 98.8% is good enough is the owner's
call.

The chain found two bugs, both fixed:
[002](bugs/002-lockstep-store-data-at-main.md) (the lockstep prefix, zero-wait)
and [003](bugs/003-load-wdata-changes-before-grant.md) (the lockstep prefix
with delays: the core broke bus rule B1 in 49 of the 80 runs).

## Generated text

Prompt "Once upon a time" (token ids 1 403 407 261 378), greedy decoding, 256
positions. This is the core's UART output; the host build, Spike and both RTL
configurations print exactly the same bytes.

```text
Once upon a time, there was a little girl named Lily. She loved to play outside in the park. One day, she saw a big, red ball. She wanted to play with it, but it was too high.
Lily's mom said, "Lily, let's go to the park." Lily was sad and didn't know what to do. She said, "I want to play with my ball." Her mom said, "I want to play with you, Lily. I will help you."
Lily was happy and said, "Thank you, mom. You are a good friend."
Lily was happy to have a new friend. She said, "Thank you, mom. You are a good friend." They played together and had lots of fun. And they lived happily ever after.
<s>
Once upon a time, there was a little girl named
[llm] positions 256 fnv1a 8c998c9c
```

`<s>` is the BOS token: the model ended the story and began another. The
engine runs a fixed number of positions, so it prints BOS instead of stopping
there as `run.c` does.

## Quality: both texts (step 1)

From `make llm-quality` (`build/llm/quality/quality.md`). Agreement is
measured teacher-forced: the int8 engine reads the float model's greedy
sequence and its argmax is compared with the float model's at every position.
Run freely, the two generations take different tokens from position 115 on.

Float, llama2.c `run.c` (greedy, 256 positions; it produces no BOS):

```text
Once upon a time, there was a little girl named Lily. She loved to play outside in the park. One day, she saw a big, red ball. She wanted to play with it, but it was too high.
Lily's mom said, "Lily, let's go to the park." Lily was sad and didn't know what to do. She said, "I want to play with your ball, but I can't find it."
Lily was sad and didn't know what to do. She said, "I'm sorry, Lily. I didn't know what to do."
Lily didn't want to help her mom, so she said, "I'm sorry, mom. I didn't know what to do." Her mom said, "Don't worry, Lily. We can help you.
```

The int8 text is the one in the previous section.

## The 256-position runs on the RTL

`scripts/regress.py run --suite llm --test llm/full`, then `make llm-report`,
which prints the tables below from the runs' log lines (RESULT, STEP, PERF,
MIX) and from Spike's count.

Both runs first used the RTL before the fix of
[bug 003](bugs/003-load-wdata-changes-before-grant.md). The fix only changes
`data_wdata_o` while a load is on the bus, which the harness does not read for
loads. The `mul_fast` run was repeated on the fixed RTL: all 269 STEP, PERF,
MIX, STACK and RESULT lines and the UART output came out identical. The
tables use that repeat for `mul_fast` and the first run for `mul_iter`
(`make llm-report LLM_RESULTS="build/results-llm-full.jsonl build/results-llm-full-fixed.jsonl"`).

### Runs

| Configuration | Cycles | Instructions | CPI | Wall time | Cycles per second | Last line |
|---|---|---|---|---|---|---|
| `mul_fast` | 8,828,915,160 | 7,238,240,437 | 1.220 | 61 min | 2.41 M | `[llm] positions 256 fnv1a 8c998c9c` |
| `mul_iter` | 15,766,041,368 | 7,238,240,437 | 2.178 | 105 min | 2.51 M | `[llm] positions 256 fnv1a 8c998c9c` |

### Cycles per token

Position k runs from the k-th start-of-position marker to the next one.

| Position | Instructions | Cycles, `mul_fast` | Cycles, `mul_iter` | CPI, `mul_fast` |
|---|---|---|---|---|
| 0 | 5,442,480 | 6,855,538 | 18,331,826 | 1.260 |
| 1 | 5,653,719 | 7,107,679 | 18,765,855 | 1.257 |
| 63 | 16,791,030 | 20,591,100 | 39,847,100 | 1.226 |
| 127 | 28,285,674 | 34,500,743 | 61,615,047 | 1.220 |
| 191 | 39,739,695 | 48,356,198 | 83,312,166 | 1.217 |
| 254 | 50,327,426 | 61,177,645 | 103,230,317 | 1.216 |

Instructions per position grow by 176,576 per position (positions 1 to 254,
a straight line through both). The first 64 positions take 880,667,774 cycles
on `mul_fast`: 6.1 minutes of simulation at this run's speed (12.4 minutes on
`mul_iter`).

**Where the growth comes from.** Everything in a position costs the same at
every position except attention: at position t, each of the 8 query heads in
each of the 5 layers reads t + 1 cached keys and values. So

    instructions(t) = a + b × (t + 1),   b = 5 × 8 × (instructions per key and head)

and the measured slope gives 176,576 / 40 = 4,414 instructions per key and
head. In `attention()` (sw/llm/llm.c) one key and head costs about 55 calls
into the soft-float library: 4 for the score (an int-to-float conversion, two
multiplies, a compare), 26 for the softmax (a subtraction, `f_exp`, an
addition) and 25 for the weighted values (a multiply, then 8 conversions, 8
multiplies and 8 additions): about 80 instructions per call.

### CPI per region

| Marker | Region | Instructions | Cycles, `mul_fast` | CPI, `mul_fast` | Cycles, `mul_iter` | CPI, `mul_iter` | Share of `mul_fast` cycles |
|---|---|---|---|---|---|---|---|
| 1 | embedding, start of position | 2,616,212 | 3,070,165 | 1.174 | 5,152,597 | 1.969 | 0.0% |
| 2 | rmsnorm | 76,045,237 | 90,638,587 | 1.192 | 162,503,803 | 2.137 | 1.0% |
| 3 | activation quantization | 102,936,913 | 131,453,543 | 1.277 | 193,860,071 | 1.883 | 1.5% |
| 4 | matrix-vector products | 558,467,275 | 695,011,047 | 1.244 | 3,049,581,799 | 5.461 | 7.9% |
| 5 | RoPE | 37,473,008 | 44,108,088 | 1.177 | 75,503,672 | 2.015 | 0.5% |
| 6 | attention | 5,922,938,794 | 7,176,974,159 | 1.212 | 11,214,155,215 | 1.893 | 81.3% |
| 7 | SwiGLU | 516,832,779 | 659,084,949 | 1.275 | 1,019,931,541 | 1.973 | 7.5% |
| 8 | residual additions | 12,964,067 | 16,687,330 | 1.287 | 16,687,330 | 1.287 | 0.2% |
| 9 | hash, argmax, text | 7,958,306 | 11,875,382 | 1.492 | 28,652,598 | 3.600 | 0.1% |

Over 256 positions attention is four fifths of the work. The residual
additions use no multiplication at all, so their cycles are the same on both
configurations.

### Instruction mix and the cost model

Counted by the harness from the retired instructions' opcodes (MIX line).
Spike's count of loads, stores, MUL and DIV (`make llm-mix`) is the same.

| Configuration | Loads | Stores | MUL | DIV | Taken branches and jumps | Load-use pairs |
|---|---|---|---|---|---|---|
| `mul_fast` | 662,783,209 | 438,931,682 | 216,785,194 | 1,184,788 | 657,995,623 | 18,800,273 |
| `mul_iter` | 662,783,209 | 438,931,682 | 216,785,194 | 1,184,788 | 657,995,623 | 18,800,273 |

With zero-wait memory the pipeline retires one instruction per cycle unless
something stalls it, and section 5.4 allows only these stalls:

- a taken branch or jump is resolved in EX, so the two younger instructions
  already in IF and ID are flushed: **2 cycles**;
- a load's data arrives in MEM and is forwarded from WB, so its consumer
  waits one cycle in EX: **1 cycle**;
- the M unit holds EX: **1 cycle per MUL** with the registered product,
  **33** with the radix-2 multiplier (32 cycles, one per multiplier bit, plus
  the result cycle), and **33 per DIV** in both.

Adding them up:

    cycles = instructions + 2 × taken + 1 × load_use + (1 or 33) × MUL + 33 × DIV

| Configuration | Model | Measured | Difference |
|---|---|---|---|
| `mul_fast` | 7,238,240,437 + 2 × 657,995,623 + 1 × 18,800,273 + 1 × 216,785,194 + 33 × 1,184,788 = 8,828,915,154 | 8,828,915,160 | +6 |
| `mul_iter` | 7,238,240,437 + 2 × 657,995,623 + 1 × 18,800,273 + 33 × 216,785,194 + 33 × 1,184,788 = 15,766,041,362 | 15,766,041,368 | +6 |

The model accounts for every cycle but 6, the same 6 in both configurations,
which fits the pipeline filling up after reset. So every stall in 8.8 billion
cycles is one of the listed kinds: there are no hidden costs, and the taken
branches and jumps (2 × 657,995,623 = 1,315,991,246 cycles, 14.9% of the
`mul_fast` run) are the biggest stall left.

### Where the instructions go

Spike's histogram of the program counter, joined with the disassembly
(`make llm-mix`, 256-position build). Spike also counts the few thousand turns
of the final spin loop that it runs before it notices `tohost`.

| Function | Instructions | Share |
|---|---|---|
| `__mulsf3` | 3,659,686,308 | 50.6% |
| `__addsf3` | 1,608,767,528 | 22.2% |
| `__floatsisf` | 441,165,704 | 6.1% |
| `main` (forward pass, inlined) | 340,740,896 | 4.7% |
| `matvec` | 328,233,984 | 4.5% |
| `__subsf3` | 307,224,346 | 4.2% |
| `__clzsi2` | 265,990,756 | 3.7% |
| `f_exp` | 120,604,523 | 1.7% |
| other soft-float routines (`__gesf2`, `__fixsfsi`, `__lesf2`, `__divsf3`) | 162,148,029 | 2.2% |
| soft-float library together (`__*sf*`, without `__clzsi2`) | 6,178,991,915 | 85.4% |

The int8 kernel is 4.5% of the instructions; soft-float is 85%, as section
9.4 expected ("Soft-float dominates"). Experiment 3 of section 9.5, a
fixed-point softmax, goes after the biggest part of it.

### Against the sizing estimate (ARCHITECTURE.md 9.4)

| Quantity | Section 9.4 (proxy engine) | Measured |
|---|---|---|
| Code / static data | 11 KB / 415 KB | 11,216 B / 417,072 B: read-only data 287,864 B (the model image is 287,324 B of it), KV cache 122,880 B, other 6,328 B; stack 320 B |
| Instructions per token at position 0 / 63 / 127 | 5.9 M / 11.4 M / 17.0 M | 5.4 M / 16.8 M / 28.3 M |
| of which matrix-vector kernels | 1.84 M, constant | 2.18 M per position (region 4 over 256 positions; the same work at every position) |
| Host, Spike and RTL hashes | identical (PicoRV32, 16 tokens) | identical (this core, 256 tokens, both configurations) |
| RTL simulation speed, one thread | about 3.3 M cycles/s (PicoRV32) | 2.41 M cycles/s (`mul_fast`) |
| 64-token story | about 4 minutes (CPI 1.4 assumed) | 6.1 minutes (CPI 1.23 measured over those positions) |

Static data and position 0 match the estimate. Attention grows twice as fast
with the position as in the proxy (176,576 against about 87,000 instructions
per position), so later tokens cost more than planned; the per-key work is
counted above.

## Experiment 1: `FAST_MUL` 0 against 1 (ARCHITECTURE.md 9.5)

### Expected gain, written before the 256-position RTL runs

The two configurations differ only in the multiplier. `directed/perf_costs`
measures what one `MUL` costs in each (region 8: 16 `MUL`s):

| Configuration | Stall cycles for 16 `MUL` | Per `MUL` |
|---|---|---|
| `mul_fast` (`FAST_MUL=1`, registered 33×33 product) | 16 | 1 |
| `mul_iter` (`FAST_MUL=0`, radix-2, one multiplier bit per cycle) | 528 | 33 |

The pipeline is in order: while a `MUL` holds EX, nothing behind it moves, and
nothing ahead of it is delayed. So each `MUL` adds exactly 33 − 1 = 32 cycles on
`mul_iter`, whatever surrounds it, and

    cycles(mul_iter) − cycles(mul_fast) = 32 × (number of MUL-family instructions)

The number of `MUL`, `MULH`, `MULHSU` and `MULHU` instructions comes from
Spike, not from the core (`make llm-mix`, Spike's `-g` histogram joined with
the disassembly):

| Build | `MUL`-family instructions | Predicted extra cycles on `mul_iter` |
|---|---|---|
| 8 positions | 2,990,050 | 95,681,600 |
| 256 positions | 216,785,194 | 6,937,126,208 |

For the 8-position build both configurations had already run when this was
written, so only the 256-position runs test the prediction.

### Measured

| | Cycles |
|---|---|
| predicted difference, (33 − 1) × 216,785,194 MUL (Spike) | 6,937,126,208 |
| measured difference, 15,766,041,368 − 8,828,915,160 | 6,937,126,208 |
| measured − predicted | +0 |

The prediction holds to the cycle (and for the 8-position runs:
156,889,558 − 61,207,958 = 95,681,600). `FAST_MUL=1` runs the story 1.786× as
fast as `FAST_MUL=0`: 44.0% fewer cycles.

**Why the gain is this size.** MULs are 3.0% of the instructions, but each
costs 32 cycles more on `mul_iter`, so they add 32 × 3.0% ≈ 0.96 to the CPI
(1.220 → 2.178). They come from two places, which the per-region cycles
separate (difference between the configurations, divided by 32):

| Region | Extra cycles on `mul_iter` | MULs |
|---|---|---|
| 4, matrix-vector products: the int8 multiply-accumulates | 2,354,570,752 | 73,580,336 |
| 6, attention: mostly `__mulsf3`, whose mantissa product uses `MUL` and `MULHU` | 4,037,181,056 | 126,161,908 |
| all other regions | 545,374,400 | 17,042,950 |

On `mul_iter` the kernel region's CPI is 5.46: the iterative multiplier makes
the int8 kernel 4.4 times slower, and attention, which is mostly soft-float,
1.56 times slower.

## Experiment 2: branch prediction (ARCHITECTURE.md 9.5)

Not done. It needs a second branch scheme in the RTL (backward taken, forward
not taken) as a configuration. The cost model above bounds what it can win:
taken branches and jumps cost 1,315,991,246 cycles, 14.9% of the `mul_fast`
run, and a static predictor can remove only part of that.
