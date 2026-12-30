#!/usr/bin/env python3
"""Tables for docs/results.md from the language model's RTL runs.

    llm_report.py --results <jsonl> [<jsonl> ...] [--mix <file>] [--test llm/full]

--results are files written by `regress.py run --suite llm --test llm/full`;
for each configuration the last passing record wins, so a later file can
replace one configuration's run. --mix is the output of `make llm-mix` for the
same build (Spike's instruction count), used for experiment 1.

Prints Markdown: the runs, cycles per token, CPI per region, the instruction
mix with the cost model, and experiment 1 when both configurations are there.
Every number comes from the harness's lines in the run (RESULT, STEP, PERF,
MIX) or from the Spike count; nothing is typed in.
"""

import argparse
import json
import re
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent

# Performance markers of sw/llm/llm.c
REGIONS = {
    1: "embedding, start of position",
    2: "rmsnorm",
    3: "activation quantization",
    4: "matrix-vector products",
    5: "RoPE",
    6: "attention",
    7: "SwiGLU",
    8: "residual additions",
    9: "hash, argmax, text",
}

# Zero-wait costs (ARCHITECTURE.md 5.4 and 5.5), as directed/perf_costs
# measures them: bubbles per event.
TAKEN_COST = 2          # taken branch or jump: IF and ID are flushed
LOAD_USE_COST = 1       # the consumer waits in EX until the load is in WB
MUL_COST = {"mul_fast": 1, "mul_iter": 33}
DIV_COST = 33

POSITIONS = [0, 1, 63, 127, 191, 254]


def n(x):
    return f"{x:,}"


def load(paths, test):
    runs = {}
    for path in paths:
        with open(path) as f:
            for line in f:
                if not line.strip():
                    continue
                r = json.loads(line)
                if r["test"] == test and r["status"] == "pass" and r["bug_id"] == 0:
                    runs[r["config"]] = r
    if not runs:
        sys.exit(f"llm_report.py: no passing {test} run in {' '.join(paths)}")
    return dict(sorted(runs.items()))


def read_mix(path):
    counts = {}
    for line in Path(path).read_text().splitlines():
        if m := re.match(r"^  (\w+)\s+([\d,]+)\s", line):
            counts[m[1]] = int(m[2].replace(",", ""))
    return counts


def last_line(r):
    p = ROOT / r["uart_path"] if r.get("uart_path") else None
    if p and p.exists():
        return p.read_text().rstrip("\n").rsplit("\n", 1)[-1]
    return "(UART file not found)"


def per_position(r):
    """[(cycles, instret)] of each position but the last, from the STEP lines."""
    s = r["steps"]
    return [(s[k + 1][0] - s[k][0], s[k + 1][1] - s[k][1]) for k in range(len(s) - 1)]


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--results", nargs="+", required=True)
    ap.add_argument("--mix", help="make llm-mix output for the same build")
    ap.add_argument("--test", default="llm/full")
    args = ap.parse_args()
    runs = load(args.results, args.test)
    configs = list(runs)

    print("### Runs\n")
    print("| Configuration | Cycles | Instructions | CPI | Wall time | Cycles per second | Last line |")
    print("|---|---|---|---|---|---|---|")
    for c, r in runs.items():
        print(f"| `{c}` | {n(r['cycles'])} | {n(r['instret'])} | {r['cycles'] / r['instret']:.3f} "
              f"| {r['wall_s'] / 60:.0f} min | {r['cycles'] / r['wall_s'] / 1e6:.2f} M "
              f"| `{last_line(r)}` |")

    print("\n### Cycles per token\n")
    print("Position k runs from the k-th start-of-position marker to the next one.\n")
    pp = {c: per_position(r) for c, r in runs.items()}
    head = " | ".join(f"Cycles, `{c}`" for c in configs)
    print(f"| Position | Instructions | {head} | CPI, `{configs[0]}` |")
    print("|---|---|" + "---|" * len(configs) + "---|")
    for k in POSITIONS:
        if k >= len(pp[configs[0]]):
            continue
        cyc, ins = pp[configs[0]][k]
        cols = " | ".join(n(pp[c][k][0]) for c in configs)
        print(f"| {k} | {n(ins)} | {cols} | {cyc / ins:.3f} |")
    first = pp[configs[0]]
    k1, k2 = 1, len(first) - 1
    slope = (first[k2][1] - first[k1][1]) / (k2 - k1)
    print(f"\nInstructions per position grow by {n(round(slope))} per position "
          f"(positions {k1} to {k2}, a straight line through both).")
    for c, r in runs.items():
        s = r["steps"]
        if len(s) > 64:
            cyc = s[64][0]
            print(f"`{c}`: the first 64 positions take {n(cyc)} cycles, "
                  f"{cyc / (r['cycles'] / r['wall_s']) / 60:.1f} min of simulation at this run's speed.")

    print("\n### CPI per region\n")
    head = " | ".join(f"Cycles, `{c}` | CPI, `{c}`" for c in configs)
    print(f"| Marker | Region | Instructions | {head} | Share of `{configs[0]}` cycles |")
    print("|---|---|---|" + "---|---|" * len(configs) + "---|")
    perf = {c: {p["marker"]: p for p in r["perf"]} for c, r in runs.items()}
    for m in sorted(perf[configs[0]]):
        p0 = perf[configs[0]][m]
        cols = " | ".join(f"{n(perf[c][m]['cycles'])} | {perf[c][m]['cycles'] / perf[c][m]['instret']:.3f}"
                          for c in configs)
        share = 100.0 * p0["cycles"] / runs[configs[0]]["cycles"]
        print(f"| {m} | {REGIONS.get(m, '?')} | {n(p0['instret'])} | {cols} | {share:.1f}% |")

    print("\n### Instruction mix and the cost model\n")
    print("Counted by the harness from the retired instructions' opcodes (MIX line).\n")
    print("| Configuration | Loads | Stores | MUL | DIV | Taken branches and jumps | Load-use pairs |")
    print("|---|---|---|---|---|---|---|")
    for c, r in runs.items():
        x = r["mix"]
        print(f"| `{c}` | {n(x['loads'])} | {n(x['stores'])} | {n(x['mul'])} | {n(x['div'])} "
              f"| {n(x['taken'])} | {n(x['load_use'])} |")
    print("\nZero-wait cost model: one cycle per instruction, plus "
          f"{TAKEN_COST} per taken branch or jump, {LOAD_USE_COST} per load-use pair, "
          f"the M unit's stall per MUL and {DIV_COST} per DIV.\n")
    print("| Configuration | Model | Measured | Difference |")
    print("|---|---|---|---|")
    for c, r in runs.items():
        x = r["mix"]
        model = (r["instret"] + TAKEN_COST * x["taken"] + LOAD_USE_COST * x["load_use"]
                 + MUL_COST[c] * x["mul"] + DIV_COST * x["div"])
        print(f"| `{c}` | {n(r['instret'])} + {TAKEN_COST} × {n(x['taken'])} + {LOAD_USE_COST} × "
              f"{n(x['load_use'])} + {MUL_COST[c]} × {n(x['mul'])} + {DIV_COST} × {n(x['div'])} "
              f"= {n(model)} | {n(r['cycles'])} | {r['cycles'] - model:+,} |")

    if args.mix:
        spike = read_mix(args.mix)
        r = runs[configs[0]]
        same = all(spike.get(k) == r["mix"][k2] for k, k2 in
                   (("load", "loads"), ("store", "stores"), ("mul", "mul"), ("div", "div")))
        print(f"\nSpike's count (`make llm-mix`) of loads, stores, MUL and DIV "
              f"{'equals' if same else 'DIFFERS FROM'} the harness's.")

    if "mul_fast" in runs and "mul_iter" in runs:
        fast, it = runs["mul_fast"], runs["mul_iter"]
        n_mul = read_mix(args.mix)["mul"] if args.mix else fast["mix"]["mul"]
        source = "Spike" if args.mix else "the harness"
        pred = (MUL_COST["mul_iter"] - MUL_COST["mul_fast"]) * n_mul
        meas = it["cycles"] - fast["cycles"]
        print("\n### Experiment 1: FAST_MUL\n")
        print("| | Cycles |")
        print("|---|---|")
        print(f"| predicted difference, (33 − 1) × {n(n_mul)} MUL ({source}) | {n(pred)} |")
        print(f"| measured difference, {n(it['cycles'])} − {n(fast['cycles'])} | {n(meas)} |")
        print(f"| measured − predicted | {meas - pred:+,} |")
        print(f"\n`FAST_MUL=1` runs {it['cycles'] / fast['cycles']:.3f}× as fast as `FAST_MUL=0` "
              f"({100.0 * (1 - fast['cycles'] / it['cycles']):.1f}% fewer cycles).")


if __name__ == "__main__":
    main()
