#!/usr/bin/env python3
"""regress.py: the only entry point for regressions (ARCHITECTURE.md 8).

    regress.py run --suite smoke|bugs|llm [--seeds N] [-j J] [--config C]
    regress.py run --test rv32ui/add [--test ...] [--seed S] [--bug N] [--delay N]
    regress.py triage [results.jsonl]
    regress.py repro <run_id> [results.jsonl]
    regress.py load results.jsonl      not implemented yet (phase 1)
    regress.py report                  not implemented yet (phase 1)

`run` builds once and runs many: it builds the programs and their Spike
traces with `make sw`, one simulator per configuration with `make sim`, then
runs every (configuration, bug, test, seed) in parallel and writes one JSON
line per run to build/results.jsonl. Logs go to build/runs/<batch>/.

Suites
  smoke   every directed test, rv32ui and rv32um, on mul_fast and mul_iter
  bugs    the smoke tests on the BUG_INJECT build, once per injected defect,
          plus a control run with no defect active
  llm     the language model on mul_fast and mul_iter (ARCHITECTURE.md 9.3):
          llm/short (8 positions, the UART output must equal the host
          build's) and llm/lockstep (the first 100,000 instructions against
          Spike). Add --delay N for random bus delays. The whole 256-position
          run is `--test llm/full`: 1 to 2 hours per configuration.
  nightly needs the random program generator (phase 3), not available yet

How each program runs comes from the files next to it in build/sw/ (the
Makefile writes them): .trace means compare every retirement with Spike,
.trap_pc means the program must trap there, .expected means its UART output
must equal that file, .plusargs adds plusargs and .timeout sets the
wall-clock limit in seconds.

A run passes only if the simulator exits normally, the log has TEST PASSED
and no error line, and its check covered something: the trace comparison
compared more than zero instructions, or the UART output equals the
expected output. Programs that trap on purpose do not use the trace
(ARCHITECTURE.md 6.4); for them the harness checks the trap itself.

Every run reproduces from (git sha, test name, seed): the seed drives the
random initial state of the simulator (+verilator+seed).
"""

import argparse
import concurrent.futures as cf
import datetime as dt
import hashlib
import json
import os
import re
import shlex
import subprocess
import sys
import time
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
BUILD = ROOT / "build"
RESULTS = BUILD / "results.jsonl"
N_BUGS = 13
RUN_TIMEOUT_S = 600

# Region costs that perf_costs.S must show with zero-wait memory
# (ARCHITECTURE.md 5.4 and 10, phase 2): region -> (instret, stall cycles).
# A taken branch or jump costs 2 cycles, a load-use pair 1, the rest nothing.
PERF_EXPECTED = {
    1: (33, 0),    # 32 independent ALU operations
    2: (17, 32),   # 16 taken branches
    3: (17, 32),   # 16 JAL
    4: (33, 32),   # 16 JALR, each with its AUIPC
    5: (17, 0),    # 16 not-taken branches
    6: (33, 16),   # 16 load-use pairs
    7: (49, 0),    # 16 loads whose consumer is 2 instructions later
}

# Text that a test must print, checked in its log.
EXPECTED_OUTPUT = {
    "directed/uart": "hello from rv32-llm-dv\n",
}

# The language model's regression programs (Makefile: llm-sw). The suite
# runs the first two; llm/full only when asked for with --test.
LLM_TESTS = ["llm/short", "llm/lockstep", "llm/full"]
LLM_SUITE = ["llm/short", "llm/lockstep"]

ERROR_LINE = re.compile(r"^(ERROR:|TEST FAILED)|%Error|%Fatal|Assertion failed")
PERF_LINE = re.compile(r"^PERF marker=(\d+) cycles=(\d+) instret=(\d+)$")
RESULT_LINE = re.compile(r"^RESULT cycles=(\d+) instret=(\d+) compared=(\d+)$")
STEP_LINE = re.compile(r"^STEP (\d+) cycle=(\d+) instret=(\d+)$")
MIX_LINE = re.compile(r"^MIX (.*)$")
STACK_LINE = re.compile(r"^STACK lowest_sp=([0-9a-f]+)$")


# ---------------------------------------------------------------------------
# Helpers
# ---------------------------------------------------------------------------
def make(*args, quiet=False):
    cmd = ["make", "--no-print-directory", *args]
    if quiet:
        return subprocess.run(cmd, cwd=ROOT, check=True, capture_output=True, text=True).stdout
    subprocess.run(cmd, cwd=ROOT, check=True)
    return ""


def make_list(target):
    return make("-s", target, quiet=True).split()


def git(*args):
    r = subprocess.run(["git", *args], cwd=ROOT, capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else None


def batch_info(config):
    sha = git("rev-parse", "HEAD")
    status = git("status", "--porcelain", "--untracked-files=no")
    return {
        "git_sha": sha or "0" * 40,           # no commit yet
        "dirty": sha is None or bool(status),
        "config": config,
        "tool_versions": tool_versions(),
        "started_at": dt.datetime.now(dt.timezone.utc).strftime("%Y-%m-%d %H:%M:%S"),
    }


_TOOL_VERSIONS = None


def tool_versions():
    global _TOOL_VERSIONS
    if _TOOL_VERSIONS is None:
        def first_line(cmd):
            try:
                out = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True).stdout
                return out.splitlines()[0].strip() if out else "unknown"
            except OSError:
                return "unknown"
        verilator = make("-s", "print-VERILATOR", quiet=True).strip()
        spike_commit = ROOT / ".tools" / "spike" / "COMMIT"
        spike = spike_commit.read_text().strip()[:12] if spike_commit.exists() else "unknown"
        cross = make("-s", "print-CC", quiet=True).strip()
        _TOOL_VERSIONS = "; ".join([
            first_line([verilator, "--version"]),
            f"spike {spike}",
            first_line([cross, "--version"]),
        ])[:255]
    return _TOOL_VERSIONS


def normalize(line):
    """First error line without times, seeds, hex values and paths."""
    s = line.strip()
    s = re.sub(r"^\[\s*\d+\]\s*", "", s)                       # Verilator time stamp
    s = re.sub(r"\S*/\S*", "<path>", s)                         # paths
    s = re.sub(r"\b0x[0-9a-fA-F]+\b", "<hex>", s)
    s = re.sub(r"\b[0-9a-fA-F]{8}\b", "<hex>", s)
    s = re.sub(r"\b(cycle|cycles|time|instruction|seed|at)\s+\d+", r"\1 <n>", s)
    s = re.sub(r"\b\d+\s*(ps|ns|us|ms|s)\b", "<time>", s)
    return s


def signature(line):
    return hashlib.sha1(normalize(line).encode()).hexdigest()[:16]


def sim_path(config, bugs, waves=False):
    name = config + ("-bugs" if bugs else "") + ("-waves" if waves else "")
    return BUILD / "sim" / name / "sim"


def build_sim(config, bugs, waves=False):
    make("sim", f"CONFIG={config}", f"BUGS={int(bugs)}", f"WAVES={int(waves)}")
    return sim_path(config, bugs, waves)


def sidecar(test, ext):
    """A file next to the test program in build/sw/, or None."""
    path = BUILD / "sw" / f"{test}.{ext}"
    return path if path.exists() else None


def test_kind(test, trap_tests):
    if test in trap_tests:
        return "trap"
    if sidecar(test, "expected"):
        return "output"
    return "trace"


def test_timeout(test):
    path = sidecar(test, "timeout")
    return int(path.read_text()) if path else RUN_TIMEOUT_S


def sim_command(sim, test, seed, bug, trap_tests, delay=0, waves=None, uart=None):
    sw = BUILD / "sw" / test
    cmd = [str(sim),
           f"+hex={sw}.hex",
           f"+tohost={(Path(f'{sw}.tohost')).read_text().strip()}",
           f"+verilator+seed+{seed}",
           "+verilator+rand+reset+2"]
    kind = test_kind(test, trap_tests)
    if kind == "trap":
        cmd.append(f"+expect_trap_pc={Path(f'{sw}.trap_pc').read_text().strip()}")
    elif kind == "trace":
        cmd.append(f"+trace={sw}.trace")
    else:
        cmd.append(f"+uart={uart}")
    plusargs = sidecar(test, "plusargs")
    if plusargs:
        cmd.extend(plusargs.read_text().split())
    if bug:
        cmd.append(f"+bug={bug}")
    if delay:
        cmd.append(f"+delay={delay}")
    if waves:
        cmd.append(f"+waves={waves}")
    return cmd


# ---------------------------------------------------------------------------
# Judging one run
# ---------------------------------------------------------------------------
def first_difference(got, expected):
    """Describe where two texts first differ."""
    n = next((i for i, (a, b) in enumerate(zip(got, expected)) if a != b), min(len(got), len(expected)))
    return (f"UART output differs from the host build at byte {n} of {len(expected)}: "
            f"expected {expected[n:n + 24]!r}, got {got[n:n + 24]!r}")


def parse_log(log_text):
    """The harness's summary lines: RESULT, PERF, STEP, MIX, STACK."""
    info = {"perf": {}, "steps": [], "mix": None, "lowest_sp": None,
            "cycles": None, "instret": None, "compared": None}
    for line in log_text.splitlines():
        if m := PERF_LINE.match(line):
            info["perf"][int(m[1])] = (int(m[2]), int(m[3]))
        elif m := RESULT_LINE.match(line):
            info["cycles"], info["instret"], info["compared"] = int(m[1]), int(m[2]), int(m[3])
        elif m := STEP_LINE.match(line):
            info["steps"].append((int(m[2]), int(m[3])))
        elif m := MIX_LINE.match(line):
            info["mix"] = {k: int(v) for k, v in (kv.split("=") for kv in m[1].split())}
        elif m := STACK_LINE.match(line):
            info["lowest_sp"] = m[1]
    return info


def judge(test, log_text, returncode, timed_out, kind, delay=0, uart_text=None, expected=None,
          timeout_s=RUN_TIMEOUT_S):
    """Returns (status, first_error_line, cycles, instret, compared, perf).

    kind: "trace" (compared with Spike), "trap" (must trap at a given pc) or
    "output" (the UART output must equal `expected`)."""
    lines = log_text.splitlines()
    info = parse_log(log_text)
    perf, cycles, instret, compared = info["perf"], info["cycles"], info["instret"], info["compared"]
    first_error = None
    passed_line = False
    for line in lines:
        if line.startswith("TEST PASSED"):
            passed_line = True
        if first_error is None and ERROR_LINE.search(line):
            first_error = line.strip()

    if timed_out:
        return "timeout", f"wall-clock timeout after {timeout_s} s", cycles, instret, compared, perf

    if first_error is None:
        if returncode != 0:
            first_error = f"simulator exited with code {returncode}"
        elif not passed_line:
            first_error = "no TEST PASSED line"
        elif kind == "trace" and not compared:
            first_error = "the trace comparison covered no instruction"
        elif kind == "output" and uart_text != expected:
            first_error = first_difference(uart_text or "", expected)

    # Checks of the runner on top of the harness verdict. The costs hold for
    # zero-wait memory only.
    if first_error is None and test == "directed/perf_costs" and delay == 0:
        for region, (exp_instret, exp_stalls) in PERF_EXPECTED.items():
            if region not in perf:
                first_error = f"perf check: region {region} missing"
                break
            c, i = perf[region]
            if i != exp_instret or c - i != exp_stalls:
                first_error = (f"perf check: region {region} retired {i} instructions with "
                               f"{c - i} stall cycles, expected {exp_instret} with {exp_stalls}")
                break
    if first_error is None and test in EXPECTED_OUTPUT and EXPECTED_OUTPUT[test] not in log_text:
        first_error = f"expected output {EXPECTED_OUTPUT[test]!r} not found"

    if first_error is None:
        return "pass", None, cycles, instret, compared, perf
    # fail: a checker reported an error; crash: the simulator stopped with no verdict
    if re.search(r"timeout|watchdog", first_error):
        status = "timeout"
    elif any(ERROR_LINE.search(line) for line in lines) or first_error.startswith(
            ("perf", "expected", "the trace", "UART")):
        status = "fail"
    else:
        status = "crash"
    return status, first_error, cycles, instret, compared, perf


def run_and_judge(cmd, test, kind, delay, uart_path, timeout_s):
    """Runs one simulation; returns (status, first, cycles, instret, compared, perf, out, wall)."""
    start = time.monotonic()
    timed_out = False
    try:
        proc = subprocess.run(cmd, cwd=ROOT, capture_output=True, text=True,
                              errors="replace", timeout=timeout_s)
        out, rc = proc.stdout + proc.stderr, proc.returncode
    except subprocess.TimeoutExpired as e:
        out = (e.stdout or b"").decode(errors="replace") if isinstance(e.stdout, bytes) else (e.stdout or "")
        rc, timed_out = -9, True
    wall = time.monotonic() - start
    uart_text = expected = None
    if kind == "output":
        expected = sidecar(test, "expected").read_text(errors="replace")
        uart_text = uart_path.read_text(errors="replace") if uart_path.exists() else ""
    verdict = judge(test, out, rc, timed_out, kind, delay, uart_text, expected, timeout_s)
    return (*verdict, out, wall)


def run_one(job, log_dir, trap_tests, delay):
    config, bug, test, seed, sim = job
    log_path = log_dir / f"{config}{'-bug' + str(bug) if bug else ''}" / test / f"seed{seed}.log"
    log_path.parent.mkdir(parents=True, exist_ok=True)
    uart_path = log_path.with_suffix(".uart")
    kind = test_kind(test, trap_tests)
    cmd = sim_command(sim, test, seed, bug, trap_tests, delay, uart=uart_path)
    status, first, cycles, instret, compared, perf, out, wall = run_and_judge(
        cmd, test, kind, delay, uart_path, test_timeout(test))
    log_path.write_text(" ".join(shlex.quote(str(c)) for c in cmd) + "\n" + out)
    info = parse_log(out)
    return {
        "test": test,
        "seed": seed,
        "bug_id": bug,
        "delay": delay,
        "status": status,
        "signature": signature(first) if first else None,
        "first_line": first,
        "cycles": cycles,
        "instret": instret,
        "compared": compared,
        "wall_s": round(wall, 3),
        "log_path": str(log_path.relative_to(ROOT)),
        "perf": [{"marker": k, "cycles": c, "instret": i} for k, (c, i) in sorted(perf.items())],
        "mix": info["mix"],
        "lowest_sp": info["lowest_sp"],
        "steps": info["steps"],
        "uart_path": str(uart_path.relative_to(ROOT)) if kind == "output" else None,
    }


# ---------------------------------------------------------------------------
# Commands
# ---------------------------------------------------------------------------
def cmd_run(args):
    if args.suite == "nightly":
        sys.exit("regress.py: the nightly suite needs the random program generator "
                 "(phase 3), which does not exist yet")

    all_tests = make_list("print-TESTS") + LLM_TESTS
    trap_tests = set(make_list("print-TRAP_TESTS"))
    if args.suite == "llm":
        tests = args.test or LLM_SUITE
    else:
        tests = args.test or [t for t in all_tests if t not in LLM_TESTS]
    unknown = [t for t in tests if t not in all_tests]
    if unknown:
        sys.exit(f"regress.py: unknown test(s): {' '.join(unknown)}")

    suite = args.suite or "custom"
    bugs_build = suite == "bugs" or bool(args.bug)
    if suite in ("smoke", "llm"):
        configs = args.config or make_list("print-CONFIGS")
    else:
        configs = args.config or ["mul_fast"]
    if suite == "bugs":
        bug_ids = [0] + list(range(1, N_BUGS + 1))     # 0: control run, no defect
    else:
        bug_ids = [args.bug or 0]
    seeds = list(range(args.seed, args.seed + args.seeds))

    # Build once.
    print(f"regress: building {len(tests)} programs and their Spike traces")
    if any(t not in LLM_TESTS for t in tests):
        make(f"-j{args.jobs}", "sw")
    if any(t in LLM_TESTS for t in tests):
        make(f"-j{args.jobs}", "llm-sw")
    sims = {c: build_sim(c, bugs_build) for c in configs}

    stamp = dt.datetime.now().strftime("%Y%m%d-%H%M%S")
    log_dir = BUILD / "runs" / (f"{stamp}-{suite}" + (f"-delay{args.delay}" if args.delay else ""))
    batches = {c: batch_info(c) for c in configs}
    jobs = [(c, b, t, s, sims[c]) for c in configs for b in bug_ids for t in tests for s in seeds]
    print(f"regress: {len(jobs)} runs on {args.jobs} jobs, logs in {log_dir.relative_to(ROOT)}")

    results = []
    with cf.ThreadPoolExecutor(max_workers=args.jobs) as pool:
        futures = {pool.submit(run_one, j, log_dir, trap_tests, args.delay): j for j in jobs}
        for n, fut in enumerate(cf.as_completed(futures), 1):
            job = futures[fut]
            rec = fut.result()
            rec["batch"] = batches[job[0]]
            rec["config"] = job[0]
            rec["bug_inject_build"] = bugs_build
            rec["suite"] = suite
            results.append(rec)
            if rec["status"] != "pass" and rec["bug_id"] == 0:
                print(f"  {rec['status'].upper():7} {job[0]} {rec['test']} seed {rec['seed']}: "
                      f"{rec['first_line']}")
            if n % max(50, len(jobs) // 10) == 0:
                print(f"  ... {n}/{len(jobs)}")

    order = {j[:4]: i for i, j in enumerate(jobs)}
    results.sort(key=lambda r: order[(r["config"], r["bug_id"], r["test"], r["seed"])])
    out = Path(args.out) if args.out else RESULTS
    out.parent.mkdir(parents=True, exist_ok=True)
    with out.open("w") as f:
        for i, rec in enumerate(results, 1):
            rec["run_id"] = i
            f.write(json.dumps(rec) + "\n")

    return summarize(results, suite, out, args.delay)


def summarize(results, suite, out, delay=0):
    print()
    clean = [r for r in results if r["bug_id"] == 0]
    by_config = {}
    for r in clean:
        by_config.setdefault(r["config"], []).append(r)
    ok = True
    for config, runs in by_config.items():
        n_pass = sum(r["status"] == "pass" for r in runs)
        compared = sum(r["compared"] or 0 for r in runs)
        output = sum(1 for r in runs if r.get("uart_path") and r["status"] == "pass")
        checks = []
        if compared or not output:
            checks.append(f"{compared} instructions compared with Spike")
        if output:
            checks.append(f"UART output equal to the host build's in {output} runs")
        print(f"{config:10} {n_pass}/{len(runs)} passed, " + ", ".join(checks)
              + (" (no defect active, BUG_INJECT build)" if suite == "bugs" else "")
              + (f", memory delays up to {delay} cycles" if delay else ""))
        ok &= n_pass == len(runs)

    llm = [r for r in clean if r["test"] in LLM_TESTS]
    if llm:
        print("language model (CPI = cycles / instret):")
        for r in llm:
            line = (f"  {r['config']:9} {r['test']:13} seed {r['seed']:<3} {r['status']:7}"
                    f" cycles {r['cycles'] or 0:>12} instret {r['instret'] or 0:>12}")
            if r["cycles"] and r["instret"]:
                line += f" CPI {r['cycles'] / r['instret']:.3f}"
            if r["test"] == "llm/lockstep":
                line += f", {r['compared'] or 0} compared with Spike"
            elif r["status"] == "pass" and r["uart_path"]:
                last = (ROOT / r["uart_path"]).read_text().rstrip("\n").rsplit("\n", 1)[-1]
                line += f", output = host build: {last}"
            print(line)

    perf = {}
    for r in clean:
        if r["test"] == "directed/perf_costs" and r["perf"]:
            perf.setdefault(r["config"], r)
    for r in perf.values():
        print(f"perf_costs on {r['config']} (stall cycles = cycles - instret):")
        for p in r["perf"]:
            exp = PERF_EXPECTED.get(p["marker"])
            note = f"expected {exp[1]}" if exp and not delay else "not checked"
            print(f"  region {p['marker']:2}: cycles {p['cycles']:4} instret {p['instret']:4} "
                  f"stalls {p['cycles'] - p['instret']:4}  ({note})")

    if suite == "bugs":
        print("\ninjected defects (detected = at least one run failed):")
        for bug in range(1, N_BUGS + 1):
            runs = [r for r in results if r["bug_id"] == bug]
            failed = [r for r in runs if r["status"] != "pass"]
            if failed:
                first = min(failed, key=lambda r: r["run_id"])
                print(f"  bug {bug:2}: detected by {len(failed):3}/{len(runs)} runs, "
                      f"e.g. {first['test']}: {first['first_line']}")
            else:
                print(f"  bug {bug:2}: NOT detected by any of {len(runs)} runs")

    print(f"\nresults: {out.relative_to(ROOT) if out.is_relative_to(ROOT) else out}")
    return 0 if ok else 1


def load_results(path):
    path = Path(path) if path else RESULTS
    if not path.exists():
        sys.exit(f"regress.py: {path} not found; run `regress.py run` first")
    with path.open() as f:
        return [json.loads(line) for line in f if line.strip()]


def cmd_triage(args):
    results = load_results(args.results)
    # Failures with an injected defect are expected; triage leaves them out.
    failures = [r for r in results if r["status"] != "pass" and r["bug_id"] == 0]
    if not failures:
        print(f"no failures in {len(results)} runs (injected-defect runs excluded)")
        return 0
    groups = {}
    for r in failures:
        groups.setdefault(r["signature"], []).append(r)
    for sig, runs in sorted(groups.items(), key=lambda kv: -len(kv[1])):
        rep = min(runs, key=lambda r: r["seed"])
        print(f"{sig}  {len(runs):4} run(s)  {rep['first_line']}")
        print(f"    reproduce: scripts/regress.py repro {rep['run_id']}"
              f"   ({rep['config']}, {rep['test']}, seed {rep['seed']})")
    return 1


def cmd_repro(args):
    results = load_results(args.results)
    match = [r for r in results if r["run_id"] == args.run_id]
    if not match:
        sys.exit(f"regress.py: no run {args.run_id} in the results")
    r = match[0]
    trap_tests = set(make_list("print-TRAP_TESTS"))
    make("llm-sw" if r["test"] in LLM_TESTS else "sw")
    sim = build_sim(r["config"], r["bug_inject_build"], waves=True)
    out_dir = BUILD / "repro" / f"run{r['run_id']}"
    out_dir.mkdir(parents=True, exist_ok=True)
    waves = out_dir / "waves.fst"
    uart = out_dir / "uart.txt"
    kind = test_kind(r["test"], trap_tests)
    cmd = sim_command(sim, r["test"], r["seed"], r["bug_id"], trap_tests,
                      r.get("delay", 0), waves=waves, uart=uart)
    print(" ".join(shlex.quote(str(c)) for c in cmd))
    status, first, *_, out, _wall = run_and_judge(cmd, r["test"], kind, r.get("delay", 0), uart,
                                                  test_timeout(r["test"]))
    log = out_dir / "sim.log"
    log.write_text(out)
    print(f"status {status}" + (f": {first}" if first else ""))
    print(f"log   {log.relative_to(ROOT)}\nwaves {waves.relative_to(ROOT)}")
    return 0


def cmd_not_yet(args):
    sys.exit(f"regress.py {args.command}: not implemented yet; it belongs to phase 1 "
             "(database, ARCHITECTURE.md 8). Results are in build/results.jsonl.")


def main():
    ap = argparse.ArgumentParser(description="Regression runner (ARCHITECTURE.md 8)")
    sub = ap.add_subparsers(dest="command", required=True)

    r = sub.add_parser("run", help="build once, run many, write results.jsonl")
    r.add_argument("--suite", choices=["smoke", "nightly", "bugs", "llm"])
    r.add_argument("--test", action="append", help="run only this test (repeatable)")
    r.add_argument("--config", action="append", help="RTL configuration (repeatable)")
    r.add_argument("--seeds", type=int, default=1, help="seeds per test (default 1)")
    r.add_argument("--seed", type=int, default=1, help="first seed (default 1)")
    r.add_argument("--bug", type=int, default=0, help="inject this defect (BUG_INJECT build)")
    r.add_argument("--delay", type=int, default=0,
                   help="random memory delays of up to N cycles (default 0: zero wait states)")
    r.add_argument("-j", "--jobs", type=int, default=os.cpu_count() or 1)
    r.add_argument("--out", help=f"results file (default {RESULTS.relative_to(ROOT)})")
    r.set_defaults(func=cmd_run)

    t = sub.add_parser("triage", help="group failures by signature")
    t.add_argument("results", nargs="?")
    t.set_defaults(func=cmd_triage)

    p = sub.add_parser("repro", help="rerun one run with waveforms")
    p.add_argument("run_id", type=int)
    p.add_argument("results", nargs="?")
    p.set_defaults(func=cmd_repro)

    for name in ("load", "report"):
        n = sub.add_parser(name, help="phase 1, not implemented yet")
        n.add_argument("rest", nargs="*")
        n.set_defaults(func=cmd_not_yet)

    args = ap.parse_args()
    if args.command == "run" and not args.suite and not args.test:
        ap.error("run needs --suite or --test")
    sys.exit(args.func(args))


if __name__ == "__main__":
    main()
