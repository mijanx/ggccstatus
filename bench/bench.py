"""Benchmark statusline candidates the way Claude Code invokes them (PLAN.md section 1.1).

Usage:
  python -I bench/bench.py --fixture fixtures/01-plain-rl-ctx-prompted-cache.json --runs 1000 \
      --candidate empty=zig-out/spike/empty-x86_64-windows.exe \
      --candidate spike=zig-out/spike/spike-x86_64-windows.exe \
      [--candidate "other=C:/path/other.exe --flag"] [--out bench/results/x.md] [--json bench/results/x.json]

The captured fixtures have a Windows working directory, so on Linux they never reach the git
reader. For a Linux measurement that does, use tools/bench-linux.sh, which writes payloads whose
working directory exists on the machine and passes the options CI uses. The --hwm measurement
needs ptrace on the launcher's own child, which Linux allows by default (Yama ptrace_scope 0 or 1).

For every candidate it measures, interleaved round-robin so drift hits all candidates equally:
  wrapped  wall time of  <shell> -c "<exe>" < fixture   (Git Bash on Windows, sh on Linux)
  direct   wall time, user+kernel CPU time, CPU cycles (Windows; finer than the 15.6 ms CPU-time tick)
           and peak memory of the exe spawned directly. On Linux, CPU time and peak memory are taken
           through --rusage-launcher (spike/rusage.zig): a child forked straight from Python inherits
           Python's peak-memory counter across exec, so its own ru_maxrss says nothing about the
           candidate. CPU time comes from a plain launcher run; peak memory from a second run with
           --hwm, which stops the candidate under ptrace at its exit and reads its VmHWM (exact to
           the page). The two runs are separate because the ptrace stop adds kernel time. Without
           the launcher those two columns read n/a.
  cold     wall time of the first run of a freshly written, never-seen file (antivirus scan on Windows)

Every run must exit 0 and print exactly what the candidate printed during warm-up, so a run that
failed to receive stdin or crashed early cannot be counted as fast. Only the candidate named "empty"
may print nothing. Candidates whose output legitimately changes between runs (a countdown, say) are
listed with --volatile and are only required to print something; give them --expect NAME=TEXT as
well, so that every run must still contain TEXT (a branch name, say) and a fallback line such as
"ggccstatus !json" cannot pass as a fast render.

The harness adds a constant spawn overhead to every number; compare candidates, not absolutes.
Candidate commands are split on whitespace: executable paths and arguments must not contain spaces
or quotes.
"""
import argparse
import json
import os
import platform
import re
import shlex
import shutil
import statistics
import subprocess
import sys
import tempfile
import time

IS_WIN = os.name == "nt"

if IS_WIN:
    import ctypes
    from ctypes import wintypes

    class _FILETIME(ctypes.Structure):
        _fields_ = [("lo", wintypes.DWORD), ("hi", wintypes.DWORD)]

    class _PMC(ctypes.Structure):
        _fields_ = [("cb", wintypes.DWORD), ("PageFaultCount", wintypes.DWORD)] + [
            (n, ctypes.c_size_t)
            for n in ("PeakWorkingSetSize", "WorkingSetSize", "QuotaPeakPagedPoolUsage", "QuotaPagedPoolUsage",
                      "QuotaPeakNonPagedPoolUsage", "QuotaNonPagedPoolUsage", "PagefileUsage", "PeakPagefileUsage")
        ]

    _k32 = ctypes.WinDLL("kernel32", use_last_error=True)
    _psapi = ctypes.WinDLL("psapi", use_last_error=True)
    _k32.GetProcessTimes.argtypes = [wintypes.HANDLE] + [ctypes.POINTER(_FILETIME)] * 4
    _psapi.GetProcessMemoryInfo.argtypes = [wintypes.HANDLE, ctypes.POINTER(_PMC), wintypes.DWORD]
    _k32.QueryProcessCycleTime.argtypes = [wintypes.HANDLE, ctypes.POINTER(ctypes.c_uint64)]

    def _ft(ft):
        return ((ft.hi << 32) | ft.lo) / 10.0  # 100 ns units -> microseconds


class Candidate:
    def __init__(self, spec):
        self.name, cmd = spec.split("=", 1)
        parts = cmd.split()
        if not os.path.exists(parts[0]):
            sys.exit(f"missing candidate {self.name}: {parts[0]}")
        self.argv = [os.path.abspath(parts[0])] + parts[1:]
        self.expected = None
        self.volatile = False
        self.must_contain = []
        self.data = {k: [] for k in ("wrapped", "direct", "cpu", "peak", "cycles", "cold")}

    def shell_argv(self):
        exe = self.argv[0].replace("\\", "/") if IS_WIN else self.argv[0]
        line = " ".join(shlex.quote(a) for a in [exe] + self.argv[1:])
        if IS_WIN:
            bash = os.environ.get("BENCH_BASH", r"C:\Program Files\Git\bin\bash.exe")
            return [bash, "-c", line]
        return ["/bin/sh", "-c", line]

    def check(self, returncode, out, what):
        if returncode != 0:
            sys.exit(f"{self.name}: {what} run exited with {returncode}")
        if self.name != "empty" and not out.strip():
            sys.exit(f"{self.name}: {what} run printed nothing")
        if self.expected is not None and not self.volatile and out != self.expected:
            sys.exit(f"{self.name}: {what} run printed {out!r}, expected {self.expected!r}")
        for text in self.must_contain:
            if text not in out:
                sys.exit(f"{self.name}: {what} run printed {out[:200]!r}, which does not contain {text!r}")


def run_piped(argv, payload, measure):
    """Spawn with pipes. Returns (wall_us, cpu_us, peak_kb, cycles, returncode, stdout)."""
    t0 = time.perf_counter_ns()
    p = subprocess.Popen(argv, stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    out, _ = p.communicate(payload)
    wall = (time.perf_counter_ns() - t0) / 1000.0
    cpu = peak = cycles = None
    if measure and IS_WIN:
        h = int(p._handle)
        c, e, k, u = _FILETIME(), _FILETIME(), _FILETIME(), _FILETIME()
        if _k32.GetProcessTimes(h, c, e, k, u):
            cpu = _ft(k) + _ft(u)
        pmc = _PMC()
        pmc.cb = ctypes.sizeof(_PMC)
        if _psapi.GetProcessMemoryInfo(h, ctypes.byref(pmc), pmc.cb):
            peak = pmc.PeakWorkingSetSize / 1024.0
        cyc = ctypes.c_uint64()
        if _k32.QueryProcessCycleTime(h, ctypes.byref(cyc)):
            cycles = float(cyc.value)
    return wall, cpu, peak, cycles, p.returncode, out


RUSAGE_LAUNCHER = None


def run_rusage_posix(argv, payload, hwm=False):
    """Run through the rusage launcher. Returns (cpu_us, peak_kb, stdout) for the candidate: with
    hwm, peak_kb is the exact high-water mark and cpu_us includes the ptrace stop; without it,
    cpu_us is clean and peak_kb is ru_maxrss, which reads 0 for a program this small."""
    p = subprocess.run([RUSAGE_LAUNCHER] + (["--hwm"] if hwm else []) + argv, input=payload, capture_output=True)
    # The launcher's line is the last thing on stderr, whatever the candidate wrote before it.
    found = re.findall(rb"ggcc-rusage maxrss_kb=(\d+)(?: hwm_kb=(-?\d+))? cpu_us=(\d+) exit=(\d+)", p.stderr)
    if not found:
        sys.exit(f"rusage launcher printed no result for {argv[0]}: {p.stderr[-200:]!r}")
    maxrss, hwm_kb, cpu, code = found[-1]
    if int(code) != 0:
        sys.exit(f"rusage launcher: {argv[0]} exited with {int(code)}")
    if hwm and (not hwm_kb or int(hwm_kb) <= 0):
        sys.exit(f"rusage launcher could not read the peak resident set of {argv[0]} (hwm_kb={hwm_kb!r})")
    return float(cpu), float(int(hwm_kb) if hwm else int(maxrss)), p.stdout


def run_direct_posix(argv, payload, exact=True, must=()):
    """POSIX direct run: wall time of the plain spawn; CPU and memory through the launcher."""
    r, w = os.pipe()
    t0 = time.perf_counter_ns()
    p = subprocess.Popen(argv, stdin=r, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
    os.close(r)
    try:
        view = memoryview(payload)
        while view:
            view = view[os.write(w, view):]
    except BrokenPipeError:
        pass  # the child exited without reading stdin (the empty baseline does)
    finally:
        os.close(w)
    out = p.stdout.read()
    _, status, _ = os.wait4(p.pid, 0)
    wall = (time.perf_counter_ns() - t0) / 1000.0
    p.returncode = os.waitstatus_to_exitcode(status)
    p.stdout.close()
    cpu = peak = None
    if RUSAGE_LAUNCHER:
        cpu, _, launched_out = run_rusage_posix(argv, payload)
        _, peak, traced_out = run_rusage_posix(argv, payload, hwm=True)
        # The measured runs must have done the same work as the timed one, which the caller checks.
        for what, got in (("launcher", launched_out), ("traced launcher", traced_out)):
            for text in must:
                if text not in got:
                    sys.exit(f"{what}: {argv[0]} printed {got[:200]!r}, which does not contain {text!r}")
            same = got == out if exact else bool(got.strip()) == bool(out.strip())
            if not same:
                sys.exit(f"{what}: {argv[0]} printed {got[:80]!r}, the plain run printed {out[:80]!r}")
    return wall, cpu, peak, None, p.returncode, out


def run_direct(argv, payload, exact=True, must=()):
    return run_piped(argv, payload, True) if IS_WIN else run_direct_posix(argv, payload, exact, must)


def summarize(xs):
    xs = sorted(x for x in xs if x is not None)
    if not xs:
        return None
    return {
        "min": xs[0],
        "median": statistics.median(xs),
        "p90": xs[min(len(xs) - 1, int(len(xs) * 0.9))],
        "mean": statistics.fmean(xs),
    }


def main():
    # Candidate output can contain characters the console code page lacks.
    sys.stdout.reconfigure(encoding="utf-8", errors="replace")
    ap = argparse.ArgumentParser()
    ap.add_argument("--fixture", required=True)
    ap.add_argument("--runs", type=int, default=1000)
    ap.add_argument("--cold-runs", type=int, default=10)
    ap.add_argument("--candidate", action="append", required=True, help='name=path  or  "name=path --flag"')
    ap.add_argument("--volatile", action="append", default=[], help="candidate whose output may change between runs")
    ap.add_argument("--expect", action="append", default=[], help="NAME=TEXT: every run of NAME must print TEXT")
    ap.add_argument("--rusage-launcher", help="Linux: path of the built spike/rusage.zig helper")
    ap.add_argument("--out")
    ap.add_argument("--json")
    args = ap.parse_args()

    global RUSAGE_LAUNCHER
    if args.rusage_launcher:
        if IS_WIN:
            sys.exit("--rusage-launcher is for Linux; Windows reads the process counters directly")
        if not os.path.exists(args.rusage_launcher):
            sys.exit(f"missing rusage launcher: {args.rusage_launcher}")
        RUSAGE_LAUNCHER = os.path.abspath(args.rusage_launcher)
    payload = open(args.fixture, "rb").read()
    cands = [Candidate(c) for c in args.candidate]
    by_name = {c.name: c for c in cands}
    for spec in args.expect:
        name, _, text = spec.partition("=")
        if name not in by_name or not text:
            sys.exit(f"--expect {spec!r}: give NAME=TEXT for a candidate named with --candidate")
        by_name[name].must_contain.append(text.encode("utf-8"))

    # Warm-up. Only the baseline named "empty" may print nothing.
    samples = {}
    for c in cands:
        for _ in range(5):
            res = run_direct(c.argv, payload, c.name not in args.volatile, c.must_contain)
        c.volatile = c.name in args.volatile
        c.check(res[4], res[5], "warm-up")
        c.expected = res[5]
        samples[c.name] = res[5].decode("utf-8", "replace").strip()

    for i in range(args.runs):
        order = cands[i % len(cands):] + cands[:i % len(cands)]
        for c in order:
            wall, _, _, _, code, out = run_piped(c.shell_argv(), payload, False)
            c.check(code, out, "wrapped")
            c.data["wrapped"].append(wall)
        for c in order:
            wall, cpu, peak, cycles, code, out = run_direct(c.argv, payload, not c.volatile, c.must_contain)
            c.check(code, out, "direct")
            c.data["direct"].append(wall)
            c.data["cpu"].append(cpu)
            c.data["peak"].append(peak)
            c.data["cycles"].append(cycles)

    # Cold runs: every copy gets unique trailing bytes so no scanner can reuse a verdict by hash.
    tmp = tempfile.mkdtemp(prefix="ggccbench-")
    try:
        for i in range(args.cold_runs):
            order = cands[i % len(cands):] + cands[:i % len(cands)]
            for c in order:
                ext = os.path.splitext(c.argv[0])[1]
                fresh = os.path.join(tmp, f"{c.name}-{i}{ext}")
                shutil.copy2(c.argv[0], fresh)
                with open(fresh, "ab") as fh:
                    fh.write(os.urandom(32))
                wall, _, _, _, code, out = run_piped([fresh] + c.argv[1:], payload, False)
                c.check(code, out, "cold")
                c.data["cold"].append(wall)
    finally:
        shutil.rmtree(tmp, ignore_errors=True)

    result = {
        "host": {"system": platform.system(), "release": platform.release(), "machine": platform.machine(),
                 "python": platform.python_version()},
        "fixture": os.path.basename(args.fixture),
        "runs": args.runs,
        "cold_runs": args.cold_runs,
        "candidates": {},
    }
    for c in cands:
        result["candidates"][c.name] = {
            "size_bytes": os.path.getsize(c.argv[0]),
            "wrapped_us": summarize(c.data["wrapped"]),
            "direct_us": summarize(c.data["direct"]),
            "cpu_us": summarize(c.data["cpu"]),
            "cpu_cycles": summarize(c.data["cycles"]),
            "peak_kb": summarize(c.data["peak"]),
            "cold_us": summarize(c.data["cold"]),
        }

    def ms(s, key="median"):
        return "n/a" if s is None else f"{s[key] / 1000.0:.2f}"

    lines = [
        f"Host: {result['host']['system']} {result['host']['release']} {result['host']['machine']}; "
        f"fixture `{result['fixture']}`; {args.runs} interleaved runs per candidate and mode; {args.cold_runs} cold runs.",
        "",
        "| Candidate | Size | Wrapped median (ms) | Wrapped min | Wrapped p90 | Direct median (ms) | Direct min | "
        "CPU median (ms) | CPU cycles median (M) | Peak memory median (KB) | Cold median (ms) |",
        "|---|---|---|---|---|---|---|---|---|---|---|",
    ]
    for c in cands:
        r = result["candidates"][c.name]
        peak = "n/a" if r["peak_kb"] is None else f"{r['peak_kb']['median']:.0f}"
        cyc = "n/a" if r["cpu_cycles"] is None else f"{r['cpu_cycles']['median'] / 1e6:.1f}"
        lines.append(
            f"| {c.name} | {r['size_bytes'] / 1024:.0f} KB | {ms(r['wrapped_us'])} | {ms(r['wrapped_us'], 'min')} | "
            f"{ms(r['wrapped_us'], 'p90')} | {ms(r['direct_us'])} | {ms(r['direct_us'], 'min')} | {ms(r['cpu_us'])} | "
            f"{cyc} | {peak} | {ms(r['cold_us'])} |"
        )
    text = "\n".join(lines) + "\n"
    print(text)
    for name, sample in samples.items():
        print(f"sample output of {name}: {sample[:200]!r}")
    if args.out:
        os.makedirs(os.path.dirname(args.out) or ".", exist_ok=True)
        with open(args.out, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(text)
    if args.json:
        os.makedirs(os.path.dirname(args.json) or ".", exist_ok=True)
        with open(args.json, "w", encoding="utf-8", newline="\n") as fh:
            json.dump(result, fh, indent=1)


if __name__ == "__main__":
    main()
