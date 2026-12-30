#!/usr/bin/env python3
"""Dynamic instruction mix of a program, counted by Spike.

    insn_mix.py --hist <file> --dump <file> [--top N]

--hist is what `spike -g` prints on stderr at exit: a line
"PC Histogram size:<n>", then one "<pc> <count>" line per pc that retired.
--dump is `objdump -d` of the same ELF. The script joins the two and prints

  - the instruction count by class: loads, stores, MUL-family, DIV-family,
    conditional branches, jumps, the rest;
  - the instruction count by function, so the share of the soft-float
    library (the __*sf* routines of libgcc) is visible;
  - what the counts predict for the FAST_MUL experiment (ARCHITECTURE.md
    9.5), before any RTL run.

The counts come from Spike and the ELF, not from the core, so they can be
written down before the RTL runs and compared with its results afterwards.
"""

import argparse
import re
import sys
from collections import Counter

# Classes by opcode (RISC-V unprivileged ISA, chapter 2 and the M chapter).
OPCODES = {0x03: "load", 0x23: "store", 0x63: "branch", 0x6F: "jal", 0x67: "jalr"}
CLASS_ORDER = ["load", "store", "mul", "div", "branch", "jal", "jalr", "other"]
CLASS_NOTE = {
    "mul": "MUL, MULH, MULHSU, MULHU",
    "div": "DIV, DIVU, REM, REMU",
    "branch": "conditional, taken or not",
}

# The M unit's stall cycles per operation, as directed/perf_costs measures
# them (regions 8 and 9): MUL 1 with FAST_MUL=1 (a registered product), 33
# with FAST_MUL=0 (radix-2: one bit per cycle for 32 cycles, plus the cycle
# the fast path also takes). DIV is radix-2 in both: 33.
MUL_STALLS = {1: 1, 0: 33}

DUMP_FUNC = re.compile(r"^([0-9a-f]+) <([^>]+)>:$")
DUMP_INSN = re.compile(r"^\s*([0-9a-f]+):\s+([0-9a-f]{8})\s")
HIST_LINE = re.compile(r"^([0-9a-f]+) (\d+)$")


def classify(word):
    opcode = word & 0x7F
    if opcode == 0x33 and (word >> 25) == 0x01:          # OP with funct7 = 1: the M extension
        return "div" if word & (1 << 14) else "mul"       # funct3 4 to 7 divide
    return OPCODES.get(opcode, "other")


def read_dump(path):
    """pc -> (instruction word, function name)."""
    insns, func = {}, "?"
    with open(path) as f:
        for line in f:
            if m := DUMP_FUNC.match(line.strip()):
                func = m[2]
            elif m := DUMP_INSN.match(line):
                insns[int(m[1], 16)] = (int(m[2], 16), func)
    return insns


def read_hist(path):
    counts = {}
    with open(path) as f:
        for line in f:
            if m := HIST_LINE.match(line.strip()):
                counts[int(m[1], 16) & 0xFFFF_FFFF] = int(m[2])   # Spike prints 64-bit pcs
    if not counts:
        sys.exit(f"insn_mix.py: no histogram lines in {path} (was Spike run with -g?)")
    return counts


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--hist", required=True, help="stderr of spike -g")
    ap.add_argument("--dump", required=True, help="objdump -d of the same ELF")
    ap.add_argument("--top", type=int, default=15, help="functions to list")
    args = ap.parse_args()

    insns = read_dump(args.dump)
    counts = read_hist(args.hist)

    by_class, by_func = Counter(), Counter()
    outside = 0
    for pc, n in counts.items():
        if pc not in insns:
            outside += n                                   # Spike's boot ROM at 0x1000
            continue
        word, func = insns[pc]
        by_class[classify(word)] += n
        by_func[func] += n
    total = sum(by_class.values())

    def pct(n):
        return f"{100.0 * n / total:5.1f}%"

    print(f"instructions retired in the ELF: {total:,} (plus {outside} outside it: Spike's boot ROM)")
    for c in CLASS_ORDER:
        note = f"  ({CLASS_NOTE[c]})" if c in CLASS_NOTE else ""
        print(f"  {c:7} {by_class[c]:>15,}  {pct(by_class[c])}{note}")

    print(f"\nby function (top {args.top}):")
    for func, n in by_func.most_common(args.top):
        print(f"  {func:24} {n:>15,}  {pct(n)}")
    soft = sum(n for f, n in by_func.items() if re.fullmatch(r"__\w*sf\w*", f))
    print(f"  soft-float library (__*sf*) together: {soft:,}  {pct(soft)}")

    mul = by_class["mul"]
    extra = (MUL_STALLS[0] - MUL_STALLS[1]) * mul
    print("\nFAST_MUL experiment (ARCHITECTURE.md 9.5): a MUL stalls EX for "
          f"{MUL_STALLS[1]} cycle with FAST_MUL=1 and {MUL_STALLS[0]} with FAST_MUL=0, and nothing")
    print("else overlaps a stall of the in-order pipeline, so FAST_MUL=0 should take")
    print(f"  ({MUL_STALLS[0]} - {MUL_STALLS[1]}) x {mul:,} = {extra:,} more cycles than FAST_MUL=1")


if __name__ == "__main__":
    main()
