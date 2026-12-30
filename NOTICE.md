# Notices

## Third-party code in this repository

Each is a git submodule in `third_party/`, pinned to one commit and never
edited (AGENTS.md rule 7). Their licenses are in their own directories.

| Component | Path | Pinned commit | License | Copyright |
|---|---|---|---|---|
| UVM 2020-3.2 for Verilator (branch `uvm-2020-3.2-vlt` of chipsalliance/uvm-verilator) | `third_party/uvm-verilator` | `1eab10a7995c` | Apache-2.0 | Accellera Systems Initiative, AMD and the other contributors listed in its `NOTICE.txt` |
| riscv-tests | `third_party/riscv-tests` | `d11abcf43810` | BSD-3-Clause | The Regents of the University of California |
| riscv-formal (YosysHQ) | `third_party/riscv-formal` | `c992aa61fdfe` | ISC | Claire Xenia Wolf |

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

## Planned, not used yet

The language-model phase (ARCHITECTURE.md 9) will use the `stories260K` model
from karpathy/tinyllamas and `run.c` from karpathy/llama2.c, by Andrej Karpathy,
as the float reference. Their licenses will be recorded here when they are
added.

## University project code

None has been imported. If any is (AGENTS.md rule 9), its authors are
credited here.
