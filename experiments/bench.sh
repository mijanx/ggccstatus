#!/bin/bash
# Compare the speed of the Zig status line and its ports on this machine. Usage: bench.sh OUTPUT_FOLDER
# Build everything first; README.md here says how. RUNS=10000 and TURNS=20 are the defaults.
#
# in-repo.md, no-repo-deep.md: whole programs, by bench/bench.py, RUNS interleaved runs of each in each mode.
# pure.txt: JSON in and line out, in a loop inside one process, so without starting a program. TURNS turns each.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; root="$(cd "$here/.." && pwd)"
mkdir -p "$1"; out="$(realpath "$1")"; cd "$root"
unset GIT_DIR GIT_CEILING_DIRECTORIES NO_COLOR CLAUDE_CONFIG_DIR
rattle="$here/rattle-renderer/bazel-bin"; blood="$here/blood-statusline/build"; native="$here/c-cpp-assembly/build"
programs=(zig asm c-static cpp-static c cpp rattle blood-static blood-default)
work="$(mktemp -d /tmp/ggcc-bench-XXXXXX)"; trap 'rm -rf "$work"' EXIT
mkdir -p "$work/repo/.git" "$work/bin"; echo "ref: refs/heads/bench-branch" > "$work/repo/.git/HEAD"
deep="$work/walk$(printf '/d%s' $(seq 1 40))"; mkdir -p "$deep"
python3 -I tools/payload.py "$work/repo" "$work/in-repo.json"
python3 -I tools/payload.py "$deep" "$work/no-repo-deep.json"
cp zig-out/spike/empty-x86_64-linux "$work/bin/empty"
cp zig-out/bin/ggccstatus-x86_64-linux "$work/bin/zig"
for p in asm c-static cpp-static c cpp; do cp "$native/$p" "$work/bin/$p"; done
cp "$rattle/ggccstatus/ggccstatus.o3" "$work/bin/rattle"
cp "$blood/static" "$work/bin/blood-static"; cp "$blood/ggccstatus" "$work/bin/blood-default"
chmod u+w "$work"/bin/*
{ date -u +%Y-%m-%dT%H:%M:%SZ; uname -srm; sed -n 's/^model name[[:space:]]*: //p' /proc/cpuinfo | head -n 1
  echo "load before: $(cut -d' ' -f1-3 /proc/loadavg)"; (cd "$work/bin"; sha256sum *; wc -c *); } > "$out/host.txt"
# All must print the same line. The countdowns may move between two programs, so there is a second and a third try.
for name in in-repo no-repo-deep; do
  for try in 1 2 3; do
    lines="$(for p in "${programs[@]}"; do COLUMNS=200 "$work/bin/$p" < "$work/$name.json"; done | sort -u | wc -l)"
    [ "$lines" = 1 ] && break
  done
  [ "$lines" = 1 ] || { echo "the programs print different lines for $name.json" >&2; exit 1; }
done
for case in in-repo:bench-branch no-repo-deep:Fable; do
  name="${case%%:*}"; text="${case#*:}"; args=(--candidate "empty=$work/bin/empty")
  for p in "${programs[@]}"; do
    args+=(--candidate "$p=$work/bin/$p" --volatile "$p" --expect "$p=$text")
  done
  COLUMNS=200 python3 -I bench/bench.py --fixture "$work/$name.json" --runs "${RUNS:-10000}" "${args[@]}" \
    --rusage-launcher zig-out/spike/rusage-x86_64-linux --out "$out/$name.md" --json "$out/$name.json" > /dev/null
done
python3 -I - "${TURNS:-20}" "$work/in-repo.json" zig-out/helpers/rattle_bench "$native"/{asm,c-static,cpp-static,c,cpp}-bench \
  "$rattle/bench_line/bench_line.o3" "$blood/static-bench" "$blood/bench" > "$out/pure.txt" <<'PY'
import os, resource, statistics, subprocess, sys
turns, data = int(sys.argv[1]), open(sys.argv[2], "rb").read()
names, programs, outputs = "zig asm c-static cpp-static c cpp rattle blood-static blood-default".split(), sys.argv[3:], set()
def cpu(program, count):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    outputs.add(subprocess.run([os.path.abspath(program), str(count)], input=data, capture_output=True, check=True).stdout)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
times = {name: [] for name in names}
for turn in range(turns):
    for name, program in zip(names, programs):
        times[name].append((cpu(program, 60001) - cpu(program, 1)) / 60000 * 1e6)
assert len(outputs) == 1, "the programs printed different lines"
for name in names:
    print(f"{name:14} {statistics.median(times[name]):6.2f} us of CPU a line (median of {turns}; least {min(times[name]):.2f}, most {max(times[name]):.2f})")
PY
echo "load after: $(cut -d' ' -f1-3 /proc/loadavg)" >> "$out/host.txt"
