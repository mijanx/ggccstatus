#!/bin/bash
# Benchmark and gate the Linux build on this machine, the way CI does on its runner (PLAN.md 1.1,
# 2.8 and 2.9). Builds the host binary and the do-nothing baseline, times both through /bin/sh and
# directly, reads their CPU time and exact peak memory, applies bench/limits.py and runs the
# system-call gates.
#
#   tools/bench-linux.sh [output prefix]      default: bench/results/raw/linux-<date>-<time>
#
# Two payloads, both with the working directory set on this machine: inside a git repository (the
# case CI gates on), and 40 directories deep with no repository above (the git reader's longest
# walk). Writes <prefix>.md/.json and <prefix>-no-repo-deep.md/.json (bench/bench.py), a
# -check.txt beside each (bench/check.py), <prefix>-host.txt (what the numbers were measured on)
# and <prefix>-gates/ (tools/linux-gates.sh).
#
# Environment:
#   RUNS=1000        interleaved runs per candidate and mode (the thresholds require 1000)
#   COLD_RUNS=10     first runs of freshly written copies
#   BENCH_CPU=N      pin the harness, and so every run, to CPU N. Unpinned by default, which is how
#                    Claude Code runs the command; pinning removes migration noise on a desktop.
#   EXTRA_CANDIDATE="name=/path/to/other-statusline --flags"
#                    also measure another status line on the same payload, for comparison only
#                    (it is not gated). It is run thousands of times: do not use a program that
#                    reaches the network or writes files on every run.
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
case "$(uname -s)-$(uname -m)" in
  Linux-x86_64) target="x86_64-linux" ;;
  Linux-aarch64) target="aarch64-linux" ;;
  *) echo "tools/bench-linux.sh runs on Linux only" >&2; exit 1 ;;
esac
prefix="${1:-bench/results/raw/linux-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$(dirname "$prefix")"
runs="${RUNS:-1000}"
cold="${COLD_RUNS:-10}"

# The caller's git and colour settings must not change what is measured (a ceiling under /tmp
# would shorten the deepest walk).
unset GIT_DIR GIT_CEILING_DIRECTORIES NO_COLOR CLAUDE_CONFIG_DIR
if [ -n "${BENCH_CPU:-}" ] && ! command -v taskset >/dev/null; then echo "BENCH_CPU needs taskset (util-linux)" >&2; exit 1; fi

bash tools/build.sh "$target" >/dev/null
bash tools/build-spike.sh "$target" >/dev/null
bin="zig-out/bin/ggccstatus-$target"

# Peak memory is only as exact as this kernel's accounting: calibrate before trusting it.
# 1000 pages touched must add 4000 KB, give or take a page (taken with address-space
# randomisation off where setarch exists, since a random stack offset moves the peak by a page).
norand=(); command -v setarch >/dev/null && norand=(setarch -R)
hwm() { "${norand[@]}" "zig-out/spike/rusage-$target" --hwm "zig-out/spike/pages-$target" "$1" < /dev/null 2>&1; }
base_line="$(hwm 0 || true)"; more_line="$(hwm 1000 || true)"
base_kb="$(sed -n 's/.*hwm_kb=\([0-9]*\).*/\1/p' <<< "$base_line")"
more_kb="$(sed -n 's/.*hwm_kb=\([0-9]*\).*/\1/p' <<< "$more_line")"
if [ -z "$base_kb" ] || [ -z "$more_kb" ]; then
  echo "could not measure peak memory at all; the launcher said: $base_line / $more_line" >&2; exit 1
fi
calibration="1000 pages added $((more_kb - base_kb)) KB (0 pages: $base_kb KB)"
if [ "$((more_kb - base_kb))" -lt 3996 ] || [ "$((more_kb - base_kb))" -gt 4004 ]; then
  echo "peak memory is not exact on this kernel: $calibration; the peak column cannot be trusted" >&2; exit 1
fi

work="$(mktemp -d "${TMPDIR:-/tmp}/ggcc-bench-XXXXXX")"
trap 'rm -rf "$work"' EXIT
branch="ggcc-bench-branch"
mkdir -p "$work/repo/.git"
printf 'ref: refs/heads/%s\n' "$branch" > "$work/repo/.git/HEAD"
# The worst case for the git reader: no repository anywhere above a deeply nested directory, so
# it examines the full 32 levels before giving up.
deep="$work/walk$(printf '/d%s' $(seq 1 40))"
mkdir -p "$deep"
python3 -I tools/payload.py "$work/repo" "$work/in-repo.json"
python3 -I tools/payload.py "$deep" "$work/no-repo-deep.json"
line="$(NO_COLOR=1 COLUMNS=200 "./$bin" < "$work/in-repo.json")"
case " $line " in *" $branch "*) ;; *) echo "the branch was not read from the test repository: $line" >&2; exit 1 ;; esac

{
  echo "date: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
  echo "kernel: $(uname -srm)"
  echo "os: $(. /etc/os-release 2>/dev/null && echo "${PRETTY_NAME:-unknown}")"
  echo "cpu: $(sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo | head -n1) ($(nproc) logical CPUs)"
  echo "governor: $(cat /sys/devices/system/cpu/cpu0/cpufreq/scaling_governor 2>/dev/null || echo unknown)"
  echo "/bin/sh: $(readlink -f /bin/sh)"
  echo "file system of the payload directory: $(stat -f -c %T "$work")"
  echo "commit: $(git rev-parse --short HEAD 2>/dev/null || echo unknown)$(git diff --quiet HEAD -- src 2>/dev/null || echo ' (src/ has uncommitted changes)')"
  echo "binary: $bin, $(wc -c < "$bin") bytes, sha256 $(sha256sum "$bin" | cut -d' ' -f1)"
  echo "peak-memory calibration: $calibration"
  echo "pinned to CPU: ${BENCH_CPU:-no}"
  echo "load average before: $(cut -d' ' -f1-3 /proc/loadavg)"
  echo "line: $line"
} > "$prefix-host.txt"
cat "$prefix-host.txt"

pin=()
[ -n "${BENCH_CPU:-}" ] && pin=(taskset -c "$BENCH_CPU")
extra=()
[ -n "${EXTRA_CANDIDATE:-}" ] && extra=(--candidate "$EXTRA_CANDIDATE" --volatile "${EXTRA_CANDIDATE%%=*}")
status=0
# name, payload, text every ggccstatus run must print
for spec in "in-repo:$work/in-repo.json:$branch" "no-repo-deep:$work/no-repo-deep.json:Fable 5.2"; do
  name="${spec%%:*}"; rest="${spec#*:}"; fixture="${rest%%:*}"; expect="${rest#*:}"
  out="$prefix"; [ "$name" = "in-repo" ] || out="$prefix-$name"
  echo "== $name"
  # COLUMNS as Claude Code sets it (PLAN.md 2.4), so that the whole line, branch included, is drawn.
  COLUMNS=200 "${pin[@]}" python3 -I bench/bench.py --fixture "$fixture" --runs "$runs" --cold-runs "$cold" \
    --candidate "empty=zig-out/spike/empty-$target" \
    --candidate "ggccstatus=$bin" \
    --volatile ggccstatus --expect "ggccstatus=$expect" "${extra[@]}" \
    --rusage-launcher "zig-out/spike/rusage-$target" \
    --out "$out.md" --json "$out.json"
  # The same thresholds the CI product job reads from bench/limits.py.
  # Assigned first so a failing limits.py stops the script: read alone would leave gate empty and
  # drop the Linux gates.
  gate_args="$(python3 -I bench/limits.py --linux-check-args)"
  read -r -a gate <<< "$gate_args"
  if [ "${#gate[@]}" -ne 4 ] || [ "${gate[0]}" != "--max-direct-delta-ms" ] || [ "${gate[2]}" != "--max-peak-delta-kb" ]; then
    echo "bench/limits.py --linux-check-args gave no usable Linux flags: '$gate_args'" >&2; exit 1
  fi
  python3 -I bench/check.py "$out.json" --candidate ggccstatus "${gate[@]}" \
    | tee "$out-check.txt" || status=1
done
echo "load average after: $(cut -d' ' -f1-3 /proc/loadavg)" >> "$prefix-host.txt"

bash tools/linux-gates.sh "$bin" "$prefix-gates" > "$prefix-gates.log" 2>&1 || { cat "$prefix-gates.log"; status=1; }
tail -n 22 "$prefix-gates.log"
echo "results: $prefix.md, $prefix-no-repo-deep.md, the .json and -check.txt beside them, $prefix-host.txt, $prefix-gates/"
exit "$status"
