"""The acceptance thresholds have one source: bench/limits.py.

  python3 -I tools/test-limits.py
  python3 -I tools/test-limits.py --reject-file <path>   # exit 1 when the file copies a gate number
  python3 -I tools/test-limits.py --reject-check <path>  # exit 1 when a check.py copies one

Rejects a workflow or bench script that gives any check.py threshold flag a
literal value, a check.py whose argparse defaults or CPU limits are not
bench/limits.py fields, and a PLAN section 1.1 or phase-6 gate list that
restates the value instead of naming the field. The embedded samples are the
product-job text from c6e86b0, where CI enforced a 0.5 ms Linux direct limit
that section 1.1 did not state, plus the 200 KiB budget written out as
204800; and two mutations each rule must catch: a workflow passing
--max-delta-ms 20 and a check.py with default=10 for --min-runs.
"""
import importlib.util
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))

# A value copied next to the flag, or the size budget spelled as a byte count.
# Every check.py flag that carries a threshold. In a workflow or script none
# of them may be followed by a literal number: only bench/limits.py output
# may supply the value.
THRESHOLD_FLAGS = (
    "--max-delta-ms",
    "--max-direct-delta-ms",
    "--max-size-kb",
    "--max-peak-delta-kb",
    "--min-runs",
)
WORKFLOW_COPIES = tuple(
    re.compile(re.escape(flag) + r"""(?:\s+|=)["']?[0-9]*\.?[0-9]+""") for flag in THRESHOLD_FLAGS
) + (
    re.compile(r"\b204800\b"),
)
# check.py options whose default must be a bench/limits.py field.
CHECK_DEFAULTS = ("--max-delta-ms", "--max-size-kb", "--min-runs")
CHECK_LIMIT_LINE = re.compile(r"^\s*limit\s*=.*$", re.M)
CHECK_COPIES = (
    re.compile(r"1\.5e6|1_500_000|1500000"),
    re.compile(r"\+\s*300\b"),
    re.compile(r"default\s*=\s*2(?:\.0)?\b"),
    re.compile(r"default\s*=\s*200(?:\.0)?\b"),
    re.compile(r"default\s*=\s*1000\b"),
)
PROSE_NUMBERS = (
    re.compile(r"\d+(?:\.\d+)?\s*ms\b"),
    re.compile(r"\d+(?:\.\d+)?\s*KiB\b"),
    re.compile(r"\d+(?:\.\d+)?\s*KB\b"),
    re.compile(r"\d+(?:\.\d+)?\s*M cycles\b"),
    re.compile(r"\b204800\b"),
)
FIX = "Read it from bench/limits.py. Do not write the number in this file."

# Product job at c6e86b0. Section 1.1 of PLAN.md at that commit stated the
# wrapped 2 ms allowance and did not mention this 0.5 ms direct limit.
PAST_CI = """\
            check_extra: "--max-direct-delta-ms 0.5"
            if [ "$size" -gt 204800 ]; then echo "$f is over the 200 KiB budget"; exit 1; fi
"""

# Mutations each rule must reject: a workflow that hands check.py its own
# wrapped allowance, and a check.py whose run minimum is written in place.
MUTANT_WORKFLOW = """\
          ${{ matrix.py }} -I bench/check.py product-out/bench.json --candidate ggccstatus --max-delta-ms 20
"""
MUTANT_CHECK = """\
import limits
    ap.add_argument("--max-delta-ms", type=float, default=limits.MAX_DELTA_MS)
    ap.add_argument("--max-size-kb", type=float, default=limits.MAX_SIZE_BYTES / 1024)
    ap.add_argument("--min-runs", type=int, default=10)
        limit = med(b, "cpu_cycles") + limits.CPU_CYCLE_MARGIN
        limit = med(b, "cpu_us") + limits.CPU_TIME_MARGIN_US
"""

WORKFLOWS = (
    ".github/workflows/ci.yml",
    ".github/workflows/release.yml",
    "tools/bench-linux.sh",
)


def workflow_problems(path, text):
    found = []
    for rx in WORKFLOW_COPIES:
        m = rx.search(text)
        if m:
            found.append(f"{path}: copies a gate number ({m.group(0)!r}). {FIX}")
    return found


def check_py_problems(path, text):
    found = []
    if "import limits" not in text:
        found.append(f"{path}: must import bench/limits.py (import limits) and use its fields")
    for rx in CHECK_COPIES:
        m = rx.search(text)
        if m:
            found.append(f"{path}: copies a gate number ({m.group(0)!r}). Use the field from bench/limits.py.")
    for flag in CHECK_DEFAULTS:
        m = re.search(r"add_argument\(\s*" + re.escape(f'"{flag}"') + r"[^)]*\)", text)
        if not m:
            found.append(f"{path}: no add_argument for {flag}")
        elif not re.search(r"default\s*=\s*limits\.", m.group(0)):
            found.append(f"{path}: the default of {flag} must be a bench/limits.py field ({m.group(0)!r})")
    lines = CHECK_LIMIT_LINE.findall(text)
    for line in lines:
        if "limits.CPU_" not in line:
            found.append(f"{path}: a CPU limit must use limits.CPU_* ({line.strip()!r})")
    for name in ("CPU_CYCLE_MARGIN", "CPU_TIME_MARGIN_US"):
        if not any(f"limits.{name}" in line for line in lines):
            found.append(f"{path}: no `limit = ...` line uses limits.{name}")
    return found


def between(text, start, end):
    i = text.find(start)
    if i < 0:
        return None
    j = text.find(end, i + len(start))
    if j < 0:
        return None
    return text[i:j]


def plan_problems(text, path="PLAN.md"):
    sections = (
        ("section 1.1", "Acceptance thresholds", "## 2. Evidence",
         ("MAX_DELTA_MS", "LINUX_DIRECT_DELTA_MS", "LINUX_PEAK_DELTA_KB", "MAX_SIZE_BYTES")),
        ("phase 6", "6. **CI gates", "7. **Rollout",
         ("MAX_DELTA_MS", "LINUX_DIRECT_DELTA_MS", "MAX_SIZE_BYTES", "CPU_CYCLE_MARGIN", "CPU_TIME_MARGIN_US")),
    )
    found = []
    for label, start, end, names in sections:
        chunk = between(text, start, end)
        where = f"{path} {label}"
        if chunk is None:
            found.append(f"{where}: section markers not found ({start!r} .. {end!r})")
            continue
        if "bench/limits.py" not in chunk:
            found.append(f"{where}: must point at bench/limits.py, the only copy of the acceptance thresholds")
        for name in names:
            if name not in chunk:
                found.append(f"{where}: must name {name} from bench/limits.py instead of copying its value")
        for rx in PROSE_NUMBERS:
            seen = []
            for m in rx.finditer(chunk):
                if m.group(0) in seen:
                    continue
                seen.append(m.group(0))
                found.append(
                    f"{where}: restates a gate number ({m.group(0)!r}). "
                    "Name the field in bench/limits.py instead of copying the value."
                )
    return found


def require_rejected(problems, label):
    if problems:
        return []
    return [f"{label}: the checker accepted a copied gate number; it must reject one"]


def main():
    if len(sys.argv) == 3 and sys.argv[1] == "--reject-file":
        problems = workflow_problems(sys.argv[2], open(sys.argv[2], encoding="utf-8").read())
        if not problems:
            sys.exit(f"{sys.argv[2]}: expected a copied gate number, found none")
        print("\n".join(problems))
        sys.exit(1)
    if len(sys.argv) == 3 and sys.argv[1] == "--reject-check":
        problems = check_py_problems(sys.argv[2], open(sys.argv[2], encoding="utf-8").read())
        if not problems:
            sys.exit(f"{sys.argv[2]}: expected a copied gate number, found none")
        print("\n".join(problems))
        sys.exit(1)
    if len(sys.argv) == 3 and sys.argv[1] == "--reject-plan":
        problems = plan_problems(open(sys.argv[2], encoding="utf-8").read(), sys.argv[2])
        if not problems:
            sys.exit(f"{sys.argv[2]}: expected a restated gate number, found none")
        print("\n".join(problems))
        sys.exit(1)
    if len(sys.argv) != 1:
        sys.exit("usage: tools/test-limits.py [--reject-file PATH | --reject-check PATH | --reject-plan PATH]")

    problems = []
    for rel in WORKFLOWS:
        problems.extend(workflow_problems(rel, open(os.path.join(ROOT, rel), encoding="utf-8").read()))
    for rel, needle in (
        (".github/workflows/ci.yml", "bench/limits.py --linux-check-args"),
        (".github/workflows/ci.yml", "bench/limits.py --size-bytes"),
        (".github/workflows/release.yml", "bench/limits.py --size-bytes"),
        ("tools/bench-linux.sh", "bench/limits.py --linux-check-args"),
    ):
        if needle not in open(os.path.join(ROOT, rel), encoding="utf-8").read():
            problems.append(f"{rel}: must obtain the threshold with `{needle}`")
    problems.extend(check_py_problems(
        "bench/check.py", open(os.path.join(ROOT, "bench/check.py"), encoding="utf-8").read()))
    problems.extend(plan_problems(open(os.path.join(ROOT, "PLAN.md"), encoding="utf-8").read()))
    problems.extend(require_rejected(
        workflow_problems("c6e86b0 .github/workflows/ci.yml", PAST_CI), "embedded c6e86b0 workflow"))
    problems.extend(require_rejected(
        workflow_problems("mutant workflow", MUTANT_WORKFLOW), "embedded --max-delta-ms 20 workflow"))
    problems.extend(require_rejected(
        check_py_problems("mutant bench/check.py", MUTANT_CHECK), "embedded --min-runs default=10 check.py"))

    spec = importlib.util.spec_from_file_location("limits", os.path.join(ROOT, "bench", "limits.py"))
    limits = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(limits)
    args = limits.linux_check_args()
    if args != f"--max-direct-delta-ms {limits.LINUX_DIRECT_DELTA_MS:g} --max-peak-delta-kb {limits.LINUX_PEAK_DELTA_KB}":
        problems.append("bench/limits.py: linux_check_args() does not print its own fields")

    if problems:
        print("\n".join(problems))
        sys.exit(1)
    print("acceptance thresholds have one source (bench/limits.py); the c6e86b0 copy and both mutations are rejected")


if __name__ == "__main__":
    main()
