#!/usr/bin/env python3
"""export_model.py: turn a llama2.c checkpoint into the int8 model image that
sw/llm/llm.c reads (ARCHITECTURE.md 9.2).

    scripts/export_model.py --model stories260K.bin --tokenizer tok512.bin \\
                            --seq-len 256 -o build/llm/model.bin

Input
  --model      llama2.c checkpoint: 7 int32 (dim, hidden_dim, n_layers,
               n_heads, n_kv_heads, vocab_size, seq_len), then float32 weights;
               a positive vocab_size means the classifier shares the token
               embedding, which the engine requires
  --tokenizer  llama2.c tokenizer: int32 max_token_length, then per token
               float32 score, int32 length, bytes

Output (little-endian; every array starts at a multiple of 4 bytes)
  header     10 x uint32: magic "RLM8", version, dim, hidden_dim, n_layers,
             n_heads, n_kv_heads, vocab_size, seq_len, image size in bytes
  tok_emb    int8 [vocab][dim], float32 scale [vocab]   (also the classifier)
  per layer  rms_att float32 [dim]
             wq int8 [dim][dim]    + float32 [dim]
             wk int8 [kv_dim][dim] + float32 [kv_dim]
             wv int8 [kv_dim][dim] + float32 [kv_dim]
             wo int8 [dim][dim]    + float32 [dim]
             rms_ffn float32 [dim]
             w1 int8 [hidden][dim] + float32 [hidden]
             w2 int8 [dim][hidden] + float32 [dim]
             w3 int8 [hidden][dim] + float32 [hidden]
  rms_final  float32 [dim]
  rope       float32 cos [seq_len][head_size/2], then sin, same shape
  vocab      uint32 offsets [vocab + 1] into a byte pool, then the pool

Quantization: one scale per output row (ARCHITECTURE.md 9.2; not runq.c,
whose groups of 64 drop the last 44 values of a 172-wide row):
  scale = max|w| / 127 (rounded to float32), q = round(w / scale).
Every weight is checked afterwards: |w - q * scale| <= scale / 2.

RoPE: cos and sin of pos * 10000^(-2f / head_size) for f < head_size / 2,
computed in double precision and rounded to float32, so the engine needs no
trigonometry. The tokens are stored decoded the way llama2.c's decode()
does it: a raw-byte token such as <0x0A> becomes the byte itself.

Only the Python standard library is used.
"""

import argparse
import math
import re
import struct
import sys
from array import array
from pathlib import Path

MAGIC = 0x384D4C52          # "RLM8" read as a little-endian uint32
VERSION = 1


def f32(x):
    """Round a Python float to the nearest float32."""
    return struct.unpack("<f", struct.pack("<f", x))[0]


class Image:
    """The output image: a byte buffer that pads every array to 4 bytes."""

    def __init__(self):
        self.buf = bytearray()

    def put(self, data):
        self.buf += data
        self.buf += bytes(-len(self.buf) % 4)

    def floats(self, values):
        self.put(struct.pack(f"<{len(values)}f", *values))


def read_checkpoint(path):
    data = Path(path).read_bytes()
    dim, hidden, n_layers, n_heads, n_kv_heads, vocab, seq_len = struct.unpack_from("<7i", data)
    weights = array("f")
    weights.frombytes(data[28:])
    if sys.byteorder != "little":
        weights.byteswap()
    cfg = dict(dim=dim, hidden=hidden, n_layers=n_layers, n_heads=n_heads,
               n_kv_heads=n_kv_heads, vocab=abs(vocab), seq_len=seq_len,
               shared=vocab > 0)
    return cfg, weights


def split_weights(cfg, w):
    """Cut the flat float array into named tensors, in llama2.c's order
    (memory_map_weights in run.c)."""
    dim, hidden, L = cfg["dim"], cfg["hidden"], cfg["n_layers"]
    head = dim // cfg["n_heads"]
    kv_dim = head * cfg["n_kv_heads"]
    shapes = [
        ("tok_emb", cfg["vocab"] * dim),
        ("rms_att", L * dim),
        ("wq", L * dim * dim),
        ("wk", L * kv_dim * dim),
        ("wv", L * kv_dim * dim),
        ("wo", L * dim * dim),
        ("rms_ffn", L * dim),
        ("w1", L * hidden * dim),
        ("w2", L * dim * hidden),
        ("w3", L * hidden * dim),
        ("rms_final", dim),
        ("freq_cis", cfg["seq_len"] * head),     # unused legacy RoPE tables
    ]
    out, pos = {}, 0
    for name, n in shapes:
        out[name] = w[pos:pos + n]
        pos += n
    if not cfg["shared"]:
        out["wcls"] = w[pos:pos + cfg["vocab"] * dim]
        pos += cfg["vocab"] * dim
    if pos != len(w):
        sys.exit(f"export_model.py: checkpoint has {len(w)} floats, the header implies {pos}")
    n_params = pos - cfg["seq_len"] * head
    return out, n_params


class Quantizer:
    """Per-row int8 quantization with an error check on every weight."""

    def __init__(self):
        self.report = []

    def rows(self, name, w, rows, cols):
        q = bytearray(rows * cols)
        scales = []
        worst_rel = 0.0
        for r in range(rows):
            row = w[r * cols:(r + 1) * cols]
            amax = max(abs(v) for v in row)
            scale = f32(amax / 127.0)
            scales.append(scale)
            if scale == 0.0:
                continue
            for j, v in enumerate(row):
                qi = max(-127, min(127, round(v / scale)))
                q[r * cols + j] = qi & 0xFF
                err = abs(v - qi * scale)
                if err > 0.5 * scale * (1 + 1e-6):
                    sys.exit(f"export_model.py: {name} row {r} col {j}: error {err} exceeds "
                             f"half a step ({scale / 2})")
                worst_rel = max(worst_rel, err / amax)
        self.report.append((name, rows, cols, worst_rel))
        return bytes(q), scales


def read_tokenizer(path, vocab):
    data = Path(path).read_bytes()
    pos = 4                                   # max_token_length, not needed
    pieces = []
    for i in range(vocab):
        _score, n = struct.unpack_from("<fi", data, pos)
        pos += 8
        piece = data[pos:pos + n]
        pos += n
        # llama2.c decode(): a piece that sscanf reads as "<0x%02hhX>" stands
        # for one raw byte.
        m = re.match(rb"<0x([0-9A-Fa-f]{1,2})", piece)
        if m:
            piece = bytes([int(m[1], 16)])
        elif b"\0" in piece:
            sys.exit(f"export_model.py: token {i} contains a NUL byte; run.c would cut it there")
        pieces.append(piece)
    if pos != len(data):
        sys.exit(f"export_model.py: {path}: {len(data) - pos} bytes left after {vocab} tokens")
    return pieces


def main():
    ap = argparse.ArgumentParser(description=__doc__.split("\n\n")[0])
    ap.add_argument("--model", required=True, help="llama2.c checkpoint (.bin)")
    ap.add_argument("--tokenizer", required=True, help="llama2.c tokenizer (.bin)")
    ap.add_argument("--seq-len", type=int, default=256,
                    help="context limit of the image (default 256, ARCHITECTURE.md 9.1)")
    ap.add_argument("-o", "--output", required=True)
    args = ap.parse_args()

    cfg, flat = read_checkpoint(args.model)
    if not cfg["shared"]:
        sys.exit("export_model.py: the engine needs a classifier shared with the token embedding")
    if args.seq_len > cfg["seq_len"]:
        sys.exit(f"export_model.py: --seq-len {args.seq_len} exceeds the model's {cfg['seq_len']}")
    t, n_params = split_weights(cfg, flat)

    dim, hidden, L = cfg["dim"], cfg["hidden"], cfg["n_layers"]
    head = dim // cfg["n_heads"]
    kv_dim = head * cfg["n_kv_heads"]
    seq = args.seq_len

    img, qz = Image(), Quantizer()
    img.put(bytes(40))                        # header, written last

    q, s = qz.rows("tok_emb", t["tok_emb"], cfg["vocab"], dim)
    img.put(q)
    img.floats(s)

    def layer_slice(name, l, n):
        return t[name][l * n:(l + 1) * n]

    for l in range(L):
        img.floats(layer_slice("rms_att", l, dim))
        for name, rows, cols in (("wq", dim, dim), ("wk", kv_dim, dim), ("wv", kv_dim, dim),
                                 ("wo", dim, dim)):
            q, s = qz.rows(f"{name}[{l}]", layer_slice(name, l, rows * cols), rows, cols)
            img.put(q)
            img.floats(s)
        img.floats(layer_slice("rms_ffn", l, dim))
        for name, rows, cols in (("w1", hidden, dim), ("w2", dim, hidden), ("w3", hidden, dim)):
            q, s = qz.rows(f"{name}[{l}]", layer_slice(name, l, rows * cols), rows, cols)
            img.put(q)
            img.floats(s)
    img.floats(t["rms_final"])

    cos, sin = [], []
    for pos in range(seq):
        for f in range(head // 2):
            angle = pos * 10000.0 ** (-2.0 * f / head)
            cos.append(math.cos(angle))
            sin.append(math.sin(angle))
    img.floats(cos)
    img.floats(sin)

    pieces = read_tokenizer(args.tokenizer, cfg["vocab"])
    offsets, pool = [0], bytearray()
    for p in pieces:
        pool += p
        offsets.append(len(pool))
    img.put(struct.pack(f"<{len(offsets)}I", *offsets))
    img.put(bytes(pool))

    header = struct.pack("<10I", MAGIC, VERSION, dim, hidden, L, cfg["n_heads"],
                         cfg["n_kv_heads"], cfg["vocab"], seq, len(img.buf))
    img.buf[:40] = header
    Path(args.output).parent.mkdir(parents=True, exist_ok=True)
    Path(args.output).write_bytes(img.buf)

    print(f"export_model.py: dim {dim}, hidden {hidden}, {L} layers, {cfg['n_heads']} heads, "
          f"{cfg['n_kv_heads']} key/value heads, vocabulary {cfg['vocab']}, context {seq}")
    print(f"export_model.py: {n_params} parameters, image {len(img.buf)} bytes -> {args.output}")
    worst = max(qz.report, key=lambda r: r[3])
    print(f"export_model.py: every weight within half a quantization step; largest error "
          f"{worst[3] * 100:.3f}% of its row's max|w| (in {worst[0]})")


if __name__ == "__main__":
    main()
