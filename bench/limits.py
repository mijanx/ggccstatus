"""Acceptance thresholds for PLAN.md section 1.1. This module is the only copy.

CI, the release workflow, tools/bench-linux.sh and bench/check.py read these
values. tools/test-limits.py rejects another copy. The Linux direct limit
was enforced from the workflow while section 1.1 did not state it (commit
c6e86b0); the same numbers were then copied into tools/bench-linux.sh.
"""

# Wrapped median, either OS: milliseconds above an empty executable run
# through the same shell wrapper.
MAX_DELTA_MS = 2.0

# Linux direct median. The wrapped allowance alone would let a sub-millisecond
# run triple.
LINUX_DIRECT_DELTA_MS = 0.5

# Linux peak resident set, KB above the empty executable, from rusage --hwm.
LINUX_PEAK_DELTA_KB = 512

# Every shipped binary.
MAX_SIZE_BYTES = 200 * 1024

# CPU above the empty executable: cycles on Windows, microseconds on Linux.
CPU_CYCLE_MARGIN = 1_500_000
CPU_TIME_MARGIN_US = 300

MIN_RUNS = 1000


def linux_check_args():
    """Flags bench/check.py needs on a Linux result."""
    return (
        f"--max-direct-delta-ms {LINUX_DIRECT_DELTA_MS:g} "
        f"--max-peak-delta-kb {LINUX_PEAK_DELTA_KB}"
    )


def main():
    import argparse

    ap = argparse.ArgumentParser(description="Print one acceptance threshold.")
    group = ap.add_mutually_exclusive_group(required=True)
    group.add_argument("--linux-check-args", action="store_true")
    group.add_argument("--size-bytes", action="store_true")
    group.add_argument("--min-runs", action="store_true")
    args = ap.parse_args()
    if args.linux_check_args:
        print(linux_check_args())
    elif args.size_bytes:
        print(MAX_SIZE_BYTES)
    else:
        print(MIN_RUNS)


if __name__ == "__main__":
    main()
