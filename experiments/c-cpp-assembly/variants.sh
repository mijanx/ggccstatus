#!/bin/bash
# The pure work of one line with other compilers, optimization levels and targets. Usage: variants.sh [TURNS]
# Needs gcc, g++ and clang, and build.sh and tools/build.sh first. Builds in a temporary folder and prints a table.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."; zig="$(bash tools/get-zig.sh)"
work="$(mktemp -d /tmp/ggcc-variants-XXXXXX)"; trap 'rm -rf "$work"' EXIT; mkdir "$work/bin"
bare=(-DBENCH -DNO_LIBC -U_FORTIFY_SOURCE -ffreestanding -fno-stack-protector -fcf-protection=none -fno-asynchronous-unwind-tables -fno-pie)
build() {  # NAME SOURCE COMPILER FLAG...
  local name="$1" source="$2"; shift 2
  "$@" "${bare[@]}" -c "$here/$source" -o "$work/$name.o"
  gcc -no-pie -static -nostdlib -s "$work/$name.o" "$here/build/start.o" -o "$work/bin/$name"
}
jobs=()
for level in -O2 -O3 "-O2 -march=x86-64-v3"; do
  for compiler in gcc clang; do
    [ "$compiler" = gcc ] && cpp=(g++) || cpp=(clang --driver-mode=g++)
    build "c $compiler $level" statusline.c "$compiler" -std=gnu23 $level & jobs+=($!)
    build "c++ $compiler $level" statusline.cpp "${cpp[@]}" -std=c++23 -fno-exceptions -fno-rtti $level & jobs+=($!)
  done
done
for job in "${jobs[@]}"; do wait "$job"; done
for mode in ReleaseSafe ReleaseFast; do for cpu in x86_64 x86_64_v3; do
  "$zig" build-exe zig-out/helpers/source/rattle_bench.zig -O $mode -fstrip -fsingle-threaded -target x86_64-linux -mcpu=$cpu \
    --cache-dir .zig-cache --global-cache-dir .zig-cache/global -femit-bin="$work/bin/zig $mode $cpu"
done; done
cp "$here/build/asm-bench" "$work/bin/assembly"
mkdir -p "$work/repo"; python3 -I tools/payload.py "$work/repo" "$work/payload.json"
python3 -I - "$work/bin" "$work/payload.json" "${1:-15}" <<'PY'
import os, resource, statistics, subprocess, sys
folder, data, turns = sys.argv[1], open(sys.argv[2], "rb").read(), int(sys.argv[3])
names, outputs = sorted(os.listdir(folder)), set()
def cpu(name, count):
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    outputs.add(subprocess.run([os.path.join(folder, name), str(count)], input=data, capture_output=True, check=True).stdout)
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    return after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime
times = {name: [] for name in names}
for turn in range(turns):
    for name in names:
        times[name].append((cpu(name, 30001) - cpu(name, 1)) / 30000 * 1e6)
assert len(outputs) == 1, "the programs printed different lines"
for name in sorted(names, key=lambda name: statistics.median(times[name])):
    print(f"{name:32} {statistics.median(times[name]):6.2f} us of CPU a line (median of {turns}; least {min(times[name]):.2f})")
PY
