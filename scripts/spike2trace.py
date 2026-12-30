#!/usr/bin/env python3
"""Convert a Spike commit log into the reference trace read by the harness.

Spike, run with --log-commits, prints one line per retired instruction
(ARCHITECTURE.md 6.4):

    core   0: 3 0x8000000c (0x02b54633) x12 0xffffffff
    core   0: 3 0x8000001c (0x00828683) x13 0x00000005 mem 0x80000088
    core   0: 3 0x80000020 (0x00a29723) mem 0x8000008e 0x0005

Each becomes one line of fixed fields that SystemVerilog reads with $fscanf:

    <pc> <insn> <rd> <rd_wdata> <mem_op> <mem_addr> <mem_wdata>

    pc, insn, rd_wdata, mem_addr, mem_wdata   8 hex digits
    rd                                        decimal, 0 when nothing is written
    mem_op                                    -- (none), L1 L2 L4 (load), S1 S2 S4 (store)

A load prints only an address, so its size comes from funct3 of the
instruction. A store prints its data, and the number of hex digits gives its
size. Spike does not print writes to x0, so an instruction that targets x0
has rd = 0 here, as on RVFI.

Rules:
  - drop everything before the first instruction at the reset PC (Spike runs
    a boot ROM at 0x1000 first)
  - stop after the store to tohost, which is included
  - fail on any line that the parser does not recognize

With --max-records N the trace is a prefix: it stops after N records and
needs no store to tohost, but the log must hold at least N. This is for long
programs such as the language model, whose full log would not fit on disk
(ARCHITECTURE.md 9.3 step 3); Spike's --instructions limits the log.
"""

import argparse
import re
import sys

RESET_PC = 0x8000_0000
OPCODE_LOAD = 0x03

LINE = re.compile(
    r"^core\s+(?P<hart>\d+):\s+(?P<priv>\d)\s+0x(?P<pc>[0-9a-f]+)\s+"
    r"\(0x(?P<insn>[0-9a-f]+)\)(?P<rest>.*)$"
)
XREG = re.compile(r"^x(\d+)$")
HEX = re.compile(r"^0x([0-9a-f]+)$")


class TraceError(Exception):
    pass


def hex_value(token, what, lineno):
    m = HEX.match(token)
    if not m:
        raise TraceError(f"line {lineno}: expected a hex {what}, got '{token}'")
    return int(m.group(1), 16), len(m.group(1))


def parse_line(line, lineno):
    """Returns (pc, insn, rd, rd_wdata, mem_op, mem_addr, mem_wdata)."""
    m = LINE.match(line)
    if not m:
        raise TraceError(f"line {lineno}: not a commit line: {line!r}")
    if len(m.group("insn")) != 8:
        raise TraceError(f"line {lineno}: not a 32-bit instruction: {line!r}")

    pc = int(m.group("pc"), 16)
    insn = int(m.group("insn"), 16)
    rd, rd_wdata = 0, 0
    mem_op, mem_addr, mem_wdata = "--", 0, 0

    tokens = m.group("rest").split()
    i = 0
    while i < len(tokens):
        tok = tokens[i]
        xm = XREG.match(tok)
        if xm and i + 1 < len(tokens):
            if rd != 0:
                raise TraceError(f"line {lineno}: two register writes: {line!r}")
            rd = int(xm.group(1))
            rd_wdata, _ = hex_value(tokens[i + 1], "register value", lineno)
            if not 0 < rd < 32:
                raise TraceError(f"line {lineno}: bad register x{rd}")
            i += 2
        elif tok == "mem" and i + 1 < len(tokens):
            if mem_op != "--":
                raise TraceError(f"line {lineno}: two memory accesses: {line!r}")
            mem_addr, _ = hex_value(tokens[i + 1], "memory address", lineno)
            if i + 2 < len(tokens) and HEX.match(tokens[i + 2]):
                mem_wdata, digits = hex_value(tokens[i + 2], "store value", lineno)
                if digits not in (2, 4, 8):
                    raise TraceError(f"line {lineno}: store of {digits} hex digits")
                mem_op = f"S{digits // 2}"
                i += 3
            else:
                if insn & 0x7F != OPCODE_LOAD:
                    raise TraceError(f"line {lineno}: memory read by a non-load: {line!r}")
                size = 1 << (((insn >> 12) & 0x7) & 0x3)
                mem_op = f"L{size}"
                i += 2
        else:
            raise TraceError(f"line {lineno}: unrecognized field '{tok}' in {line!r}")

    if int(m.group("hart")) != 0 or int(m.group("priv")) != 3:
        raise TraceError(f"line {lineno}: expected hart 0 in machine mode: {line!r}")
    return pc, insn, rd, rd_wdata, mem_op, mem_addr, mem_wdata


def convert(lines, tohost, max_records=0):
    out = []
    started = False
    for lineno, line in enumerate(lines, 1):
        if max_records and len(out) == max_records:
            return out
        line = line.rstrip("\n")
        if not line.strip():
            continue
        rec = parse_line(line, lineno)
        if not started:
            if rec[0] != RESET_PC:
                continue
            started = True
        out.append(rec)
        mem_op, mem_addr = rec[4], rec[5]
        if mem_op.startswith("S") and (mem_addr & ~0x3) == (tohost & ~0x3):
            return out
    if not started:
        raise TraceError(f"no instruction at the reset PC {RESET_PC:#010x}")
    if max_records:
        if len(out) == max_records:
            return out
        raise TraceError(f"only {len(out)} records, --max-records asks for {max_records}")
    raise TraceError(f"no store to tohost ({tohost:#010x}) in the log")


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n")[0])
    ap.add_argument("log", help="Spike log written with --log-commits")
    ap.add_argument("--tohost", required=True, help="address of tohost, hex")
    ap.add_argument("--max-records", type=int, default=0,
                    help="stop after this many records; the trace is then a prefix")
    ap.add_argument("-o", "--output", help="trace file (default: stdout)")
    args = ap.parse_args()

    try:
        with open(args.log) as f:
            records = convert(f, int(args.tohost, 16), args.max_records)
    except TraceError as e:
        sys.exit(f"spike2trace: {args.log}: {e}")

    text = "".join(
        f"{pc:08x} {insn:08x} {rd} {wd:08x} {op} {addr:08x} {data:08x}\n"
        for pc, insn, rd, wd, op, addr, data in records
    )
    if args.output:
        with open(args.output, "w") as f:
            f.write(text)
    else:
        sys.stdout.write(text)


if __name__ == "__main__":
    main()
