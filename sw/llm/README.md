# sw/llm/

The language model of ARCHITECTURE.md 9: `stories260K` (dim 64, 5 layers, 8
heads, 4 key/value heads, FFN 172, vocabulary 512), int8, greedy, from the
prompt "Once upon a time".

| File | What it is |
|---|---|
| `llm.c` | the engine: one source for the host and the core. Its header explains the numerics |
| `model_blob.S` | links the model image (`build/llm/model.bin`) into the program as `model_blob` |
| `test_llm.c` | host unit tests: `exp`, `sqrt`, quantization, matrix-vector product, FNV-1a, argmax, text, and the image against the float checkpoint |
| `ref_float.c` | float reference harness around llama2.c's `run.c` (included as is): token ids, argmax per position, text |

`scripts/export_model.py` writes the image: int8 weights with one float scale
per row, the RMS weights, precomputed RoPE tables, and the vocabulary.

## Numerics

- weights int8, one scale per row; activations quantized per vector before
  each matrix-vector product; the query of each head too, for the int8
  product with the key cache
- KV cache int8, one scale per head and position
- everything else float32: on the core through GCC's soft-float library
- `exp` (Cody-Waite reduction and a degree-6 Taylor polynomial) and `sqrt`
  (four Newton steps) are written in `llm.c`, so the host and the core never
  call libm
- `-ffp-contract=off`, no fast-math: every float operation in the source is
  one IEEE-754 single-precision operation, so the host's SSE unit and the
  soft-float library produce the same bits

The output is the text, then `[llm] positions <n> fnv1a <hash>`, where the
hash covers the bits of every logit of every position. The host, Spike and
the RTL must print the same bytes (ARCHITECTURE.md 9.3, step 2).

## Builds

| Build | Positions | Used by |
|---|---|---|
| `build/llm/short/` | 8 | `make llm-exact`; `llm/short` on the RTL (about 30 s on `mul_fast`) |
| `build/llm/full/` | 256 | `make llm-quality`, `make llm-exact`, `make llm-mix`; `llm/lockstep` and `llm/full` on the RTL |

```sh
make llm-unit       # unit tests
make llm-quality    # int8 against float run.c: agreement and both texts
make llm-exact      # host and Spike print the same bytes
make llm-mix        # Spike's instruction count by class and by function
scripts/regress.py run --suite llm                    # RTL: short, and the lockstep prefix
scripts/regress.py run --suite llm --test llm/full    # RTL: 256 positions
make llm-report     # tables for docs/results.md from the llm/full runs
```

## Performance markers

`slti x0, x0, <id>` (ARCHITECTURE.md 5.2) splits each position into regions
for the perf harness: 1 embedding and start of position, 2 rmsnorm, 3
activation quantization, 4 matrix-vector products, 5 RoPE, 6 attention, 7
SwiGLU, 8 residual additions, 9 hash, argmax and text. `+step_marker=1` makes
the harness print one `STEP` line per position, which gives the cycles per
token.

Results: [docs/results.md](../../docs/results.md).
