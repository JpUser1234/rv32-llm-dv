# AGENTS.md

Rules for coding agents working in this repository, copied from section 2 of
[ARCHITECTURE.md](ARCHITECTURE.md). ARCHITECTURE.md is the specification:
when code and that document disagree, stop and ask the owner; do not silently
change either one.

## 2. Rules for the coding agent

Copy this section into `AGENTS.md` in the first commit.

1. Work **one phase at a time** (section 10). Do not start a phase until every acceptance check of the previous one passes. Stop at the end of each phase and report.
2. Never weaken a check to make a test pass. If a scoreboard, assertion or coverage goal fails, find the cause. Changing the checker needs the owner's approval and a written reason.
3. The checker must not share logic with the design. Do not copy RTL expressions into the predictor, and do not derive expected values from DUT signals.
4. Every bug found gets a file in `docs/bugs/NNN-title.md`: symptom, seed, waveform window, first wrong cycle. **Leave "Root cause" and "Lesson" empty for the owner to write.**
5. Every random test must reproduce from `(git sha, test name, seed)`.
6. RTL is synthesizable SystemVerilog: `always_ff`, `always_comb`, `logic`, no latches, no `#` delays, no `initial` blocks outside `` `ifdef `` simulation guards. `verilator --lint-only -Wall` on `rtl/` must be clean, and each waiver needs a comment.
7. Third-party code goes in `third_party/` as pinned submodules and is never edited.
8. State what was run and what was not. Do not report a result that was not produced by a command in this repository.
9. Code already written for a university group project may be imported only into `rtl/`, with its authors credited in `NOTICE.md`.
