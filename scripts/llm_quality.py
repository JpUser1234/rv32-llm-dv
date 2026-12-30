#!/usr/bin/env python3
"""llm_quality.py: the int8 engine against llama2.c's float run.c
(ARCHITECTURE.md 9.3, step 1). `make llm-quality` calls it.

Top-1 agreement is measured with teacher forcing: both models read the same
token sequence, the one the float model generates greedily from the prompt,
and at each of the N positions the argmax of the int8 logits is compared with
the argmax of the float logits. Comparing two free-running generations would
not measure this: after their first different token the two models read
different inputs. The free-running texts of both models are reported as well,
with the first position where they differ.

Before measuring, two checks that the comparison itself is sound:
  - the engine's fixed prompt ids equal llama2.c's encoding of the prompt
  - the float harness (sw/llm/ref_float.c) prints what run.c's own CLI prints
    with temperature 0, up to the first BOS, where the CLI stops

The specification asks to report the agreement; it sets no threshold, so
this script fails only if one of the checks above fails or a tool fails.
"""

import argparse
import subprocess
import sys
from pathlib import Path


def run(cmd, **kw):
    r = subprocess.run([str(c) for c in cmd], capture_output=True, text=True, errors="replace", **kw)
    if r.returncode != 0:
        sys.exit(f"llm_quality: {' '.join(map(str, cmd))} failed ({r.returncode}):\n{r.stderr}")
    return r.stdout


def read_trace(path):
    """Lines '<pos> <input token> <argmax token>' -> (inputs, argmaxes)."""
    inputs, best = [], []
    for line in Path(path).read_text().splitlines():
        pos, tok, arg = map(int, line.split())
        if pos != len(inputs):
            sys.exit(f"llm_quality: {path}: position {pos} out of order")
        inputs.append(tok)
        best.append(arg)
    return inputs, best


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--ref", required=True, help="build/llm/ref_float")
    ap.add_argument("--run", required=True, help="llama2.c run.c built as is")
    ap.add_argument("--engine", required=True, help="host build of sw/llm/llm.c")
    ap.add_argument("--model", required=True)
    ap.add_argument("--tokenizer", required=True)
    ap.add_argument("--prompt", required=True)
    ap.add_argument("--positions", type=int, required=True)
    ap.add_argument("--out", required=True, help="output directory")
    args = ap.parse_args()
    out = Path(args.out)
    out.mkdir(parents=True, exist_ok=True)
    n = args.positions
    ok = True

    # 1. the prompt ids
    ref_ids = run([args.ref, args.model, args.tokenizer, 0, args.prompt, "--encode"]).split()
    eng_ids = run([args.engine, "--prompt-ids"]).split()
    if ref_ids != eng_ids:
        print(f"FAIL prompt ids: engine {' '.join(eng_ids)}, llama2.c encode() {' '.join(ref_ids)}")
        ok = False
    else:
        print(f"prompt ids: {' '.join(eng_ids)} (\"{args.prompt}\", as llama2.c encodes it)")

    # 2. float model, greedy, and run.c's own CLI
    float_text = run([args.ref, args.model, args.tokenizer, n, args.prompt,
                      "--trace", out / "float.trace"])
    (out / "float.txt").write_text(float_text)
    cli_text = run([args.run, args.model, "-z", args.tokenizer, "-t", "0.0", "-n", n,
                    "-i", args.prompt])
    bos = float_text.find("\n<s>\n")
    expected_cli = float_text if bos < 0 else float_text[:bos] + "\n"
    if cli_text != expected_cli:
        print("FAIL the float harness differs from run.c's CLI")
        ok = False
    else:
        stop = "the whole text" if bos < 0 else "up to the first BOS"
        print(f"float harness = run.c CLI with -t 0.0 -n {n} ({stop})")

    # 3. int8 engine, teacher-forced on the float model's sequence
    f_in, f_best = read_trace(out / "float.trace")
    (out / "forced.tokens").write_text(" ".join(map(str, f_in + [f_best[-1]])) + "\n")
    run([args.engine, "--force", out / "forced.tokens", "--trace", out / "int8_forced.trace"])
    q_in, q_best = read_trace(out / "int8_forced.trace")
    if q_in != f_in or len(q_best) != n or len(f_best) != n:
        sys.exit("llm_quality: the forced run did not read the float model's sequence")
    agree = sum(a == b for a, b in zip(f_best, q_best))
    misses = [p for p in range(n) if f_best[p] != q_best[p]]

    # 4. int8 engine, free-running (its normal output)
    int8_out = run([args.engine, "--trace", out / "int8.trace"])
    (out / "int8.txt").write_text(int8_out)
    i_in, _ = read_trace(out / "int8.trace")
    diverge = next((p for p in range(min(len(i_in), len(f_in))) if i_in[p] != f_in[p]), None)
    int8_text, _, hash_line = int8_out.rstrip("\n").rpartition("\n")

    lines = [
        f"# Quality: int8 engine against float run.c ({n} positions)",
        "",
        f"- prompt: \"{args.prompt}\", token ids {' '.join(eng_ids)}",
        f"- top-1 agreement, teacher-forced on the float model's greedy sequence: "
        f"**{agree}/{n} = {100.0 * agree / n:.1f}%**",
        f"- positions where the argmax differs: {', '.join(map(str, misses)) or 'none'}",
        f"- free-running generations: "
        + ("identical over all positions" if diverge is None
           else f"first different input token at position {diverge}"),
        f"- int8 engine: `{hash_line}`",
        "",
        "## Float (llama2.c run.c, greedy)",
        "",
        "```text",
        float_text.rstrip("\n"),
        "```",
        "",
        "## int8 engine (sw/llm/llm.c, host build)",
        "",
        "```text",
        int8_text.rstrip("\n"),
        "```",
        "",
    ]
    (out / "quality.md").write_text("\n".join(lines))
    print(f"top-1 agreement (teacher-forced): {agree}/{n} = {100.0 * agree / n:.1f}%")
    print(f"argmax differs at positions: {', '.join(map(str, misses)) or 'none'}")
    print("free-running: " + ("identical" if diverge is None else f"first difference at position {diverge}"))
    print(f"report: {out / 'quality.md'}")
    return 0 if ok else 1


if __name__ == "__main__":
    sys.exit(main())
