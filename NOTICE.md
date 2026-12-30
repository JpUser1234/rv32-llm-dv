# Notices

## Third-party code in this repository

Each is a git submodule in `third_party/`, pinned to one commit and never
edited (AGENTS.md rule 7). Their licenses are in their own directories.

| Component | Path | Pinned commit | License | Copyright |
|---|---|---|---|---|
| UVM 2020-3.2 for Verilator (branch `uvm-2020-3.2-vlt` of chipsalliance/uvm-verilator) | `third_party/uvm-verilator` | `1eab10a7995c` | Apache-2.0 | Accellera Systems Initiative, AMD and the other contributors listed in its `NOTICE.txt` |
| riscv-tests | `third_party/riscv-tests` | `d11abcf43810` | BSD-3-Clause | The Regents of the University of California |
| riscv-formal (YosysHQ) | `third_party/riscv-formal` | `c992aa61fdfe` | ISC | Claire Xenia Wolf |
| llama2.c (karpathy/llama2.c) | `third_party/llama2.c` | `350e04fe3543` | MIT | Andrej Karpathy ("Copyright (c) 2023 Andrej") |

llama2.c's `run.c` is the float reference of the quality check: `make
llm-quality` builds it unchanged, and `sw/llm/ref_float.c` includes it (with
its own `TESTING` switch, which leaves out its `main`) to read out the token
ids and argmaxes. The int8 engine, `sw/llm/llm.c`, is written for this
repository; it reads the model through its own exporter,
`scripts/export_model.py`, and uses no code from `run.c` or `runq.c`.

`sw/riscv_test_env/riscv_test.h` is written for this repository. It provides
the `RVTEST_*` macros that the riscv-tests sources expect, without CSRs, and
contains no code from the riscv-tests environment.

## Tools built from source, not redistributed

`scripts/setup.sh` downloads and builds these into `.tools/`, which is not
part of the repository.

| Tool | Version | License | Copyright |
|---|---|---|---|
| Verilator | `v5.054` | LGPL-3.0-only or Artistic-2.0 | Wilson Snyder and the Verilator contributors |
| Spike (riscv-software-src/riscv-isa-sim) | `7d673bdd2582` | BSD-3-Clause | The Regents of the University of California |

## Model, downloaded, not redistributed

`scripts/setup.sh` downloads these into `.tools/model/stories260K/` and checks
their SHA-256; they are not part of the repository.

| File | Source | Revision | License | Author |
|---|---|---|---|---|
| `stories260K.bin`, `tok512.bin` | huggingface.co/karpathy/tinyllamas, folder `stories260K` | `0bd21da7698e` | MIT (the repository's license tag) | Andrej Karpathy; a small Llama 2 architecture model trained on the TinyStories dataset |

## University project code

None has been imported. If any is (AGENTS.md rule 9), its authors are
credited here.
