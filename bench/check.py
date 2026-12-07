"""Gate a bench.py JSON result against bench/limits.py (PLAN.md section 1.1).

  python -I bench/check.py result.json --candidate ggccstatus [--baseline empty] [--beats previous]
                           [--max-delta-ms N] [--max-direct-delta-ms N] [--max-size-kb N] [--min-runs N]
                           [--max-peak-delta-kb N]

Checks, for `--candidate` against `--baseline` (the do-nothing executable):
  - wrapped median within --max-delta-ms of the baseline's (default: limits.MAX_DELTA_MS)
  - direct median within --max-direct-delta-ms of the baseline's (default: the same as --max-delta-ms)
  - CPU no more than limits.CPU_CYCLE_MARGIN cycles on Windows, or limits.CPU_TIME_MARGIN_US
    microseconds on Linux, above the baseline. A child process's CPU is not counted; process
    creation is ruled out by the import gate on Windows and the system-call allowlist on Linux.
  - binary size at most --max-size-kb (default: limits.MAX_SIZE_BYTES, in KiB)
  - with --max-peak-delta-kb, peak memory no more than that many KB above the baseline's. Meant for
    Linux results taken with the rusage launcher's --hwm mode, which are exact to the page; the
    check fails if either peak is missing or zero, since zero means it was not measured
  - the result comes from at least --min-runs runs per candidate (default: limits.MIN_RUNS)
With `--beats NAME` it also requires the candidate to be strictly better than NAME on wrapped
median, direct median, CPU (cycles where present, else CPU time) and peak memory.
Prints one line per check and exits 1 if any fails.
"""
import argparse
import json
import sys
from pathlib import Path

# python -I does not put the script directory on sys.path. The thresholds live beside this file.
sys.path.insert(0, str(Path(__file__).resolve().parent))
import limits


def med(entry, key):
    value = entry.get(key)
    return None if value is None else value["median"]


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("result")
    ap.add_argument("--candidate", required=True)
    ap.add_argument("--baseline", default="empty")
    ap.add_argument("--beats")
    ap.add_argument("--max-delta-ms", type=float, default=limits.MAX_DELTA_MS)
    ap.add_argument("--max-direct-delta-ms", type=float)
    ap.add_argument("--max-size-kb", type=float, default=limits.MAX_SIZE_BYTES / 1024)
    ap.add_argument("--min-runs", type=int, default=limits.MIN_RUNS)
    ap.add_argument("--max-peak-delta-kb", type=float)
    args = ap.parse_args()
    if args.candidate == args.baseline:
        sys.exit("the candidate and the baseline are the same entry")

    result = json.load(open(args.result))
    cands = result["candidates"]
    on_windows = result.get("host", {}).get("system") == "Windows"
    for name in filter(None, (args.candidate, args.baseline, args.beats)):
        if name not in cands:
            sys.exit(f"{args.result} has no candidate named {name}")
    c, b = cands[args.candidate], cands[args.baseline]
    for name, entry in ((args.candidate, c), (args.baseline, b)):
        for key in ("wrapped_us", "direct_us"):
            if med(entry, key) is None:
                sys.exit(f"{args.result}: {name} has no {key} measurement")
    failed = []

    def check(label, ok, detail):
        print(f"{'ok  ' if ok else 'FAIL'} {label}: {detail}")
        if not ok:
            failed.append(label)

    check(f"at least {args.min_runs} runs per candidate", result.get("runs", 0) >= args.min_runs, f"{result.get('runs')} runs")
    direct_limit = args.max_delta_ms if args.max_direct_delta_ms is None else args.max_direct_delta_ms
    for key, label, limit_ms in (("wrapped_us", "wrapped median", args.max_delta_ms), ("direct_us", "direct median", direct_limit)):
        delta = (med(c, key) - med(b, key)) / 1000.0
        check(f"{label} within {limit_ms:g} ms of {args.baseline}", delta <= limit_ms,
              f"{med(c, key) / 1000:.2f} ms vs {med(b, key) / 1000:.2f} ms (delta {delta:+.2f} ms)")

    # CPU: a fixed margin over the do-nothing baseline, several times the run-to-run noise.
    if med(c, "cpu_cycles") is not None and med(b, "cpu_cycles") is not None:
        limit = med(b, "cpu_cycles") + limits.CPU_CYCLE_MARGIN
        check("CPU cycles close to the baseline", med(c, "cpu_cycles") <= limit,
              f"{med(c, 'cpu_cycles') / 1e6:.1f} M vs {med(b, 'cpu_cycles') / 1e6:.1f} M (limit {limit / 1e6:.1f} M)")
    elif on_windows:
        # CPU time on Windows has a 15.6 ms tick and reads 0 for a program this small, so falling
        # back to it would make this check meaningless.
        check("CPU cycles were measured", False, "missing on a Windows result")
    elif med(c, "cpu_us") is not None and med(b, "cpu_us") is not None:
        limit = med(b, "cpu_us") + limits.CPU_TIME_MARGIN_US
        check("CPU time close to the baseline", med(c, "cpu_us") <= limit,
              f"{med(c, 'cpu_us') / 1000:.2f} ms vs {med(b, 'cpu_us') / 1000:.2f} ms (limit {limit / 1000:.2f} ms)")
    else:
        check("CPU was measured", False, "neither cycles nor CPU time present for candidate and baseline")

    if args.max_peak_delta_kb is not None:
        mine, base = med(c, "peak_kb"), med(b, "peak_kb")
        if not mine or not base:
            check("peak memory was measured", False, f"{args.candidate} {mine!r} KB, {args.baseline} {base!r} KB")
        else:
            check(f"peak memory within {args.max_peak_delta_kb:g} KB of {args.baseline}", mine - base <= args.max_peak_delta_kb,
                  f"{mine:.0f} KB vs {base:.0f} KB (delta {mine - base:+.0f} KB)")

    size_kb = c["size_bytes"] / 1024.0
    check(f"binary at most {args.max_size_kb:g} KiB", size_kb <= args.max_size_kb, f"{size_kb:.0f} KiB")

    if args.beats:
        o = cands[args.beats]
        cpu_key = "cpu_cycles" if med(c, "cpu_cycles") is not None and med(o, "cpu_cycles") is not None else "cpu_us"
        for key, label, unit, scale in (("wrapped_us", "wrapped median", "ms", 1000.0), ("direct_us", "direct median", "ms", 1000.0),
                                        (cpu_key, "CPU", "M cycles" if cpu_key == "cpu_cycles" else "ms",
                                         1e6 if cpu_key == "cpu_cycles" else 1000.0),
                                        ("peak_kb", "peak memory", "KB", 1.0)):
            mine, theirs = med(c, key), med(o, key)
            if mine is None or theirs is None:
                check(f"{label} better than {args.beats}", False, "not measured")
                continue
            check(f"{label} better than {args.beats}", mine < theirs, f"{mine / scale:.2f} vs {theirs / scale:.2f} {unit}")

    if failed:
        sys.exit(f"{len(failed)} threshold(s) not met")
    print("all thresholds met")


if __name__ == "__main__":
    main()
