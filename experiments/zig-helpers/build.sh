#!/bin/bash
# Build the Zig programs that the experiments are compared with, and nothing that ships:
#   zig-out/helpers/rattle_oracle   frames, each with what the Zig renderer prints for it
#   zig-out/helpers/rattle_bench    the pure work of one line, in a loop
#   zig-out/helpers/line.a          the pure work of one line, as a C function for c-cpp-assembly/cross_check.c
# The flags are those of tools/build.sh. Zig can't import files from above a program's own folder, so this builds from a copy of the sources.
set -euo pipefail
here="$(cd "$(dirname "$0")" && pwd)"; cd "$here/../.."
zig="$(bash tools/get-zig.sh)"; work=zig-out/helpers/source
rm -rf "$work"; mkdir -p "$work"
cp -r src tests fixtures "$here"/*.zig "$work/"
flags=(-O ReleaseSafe -fstrip -fsingle-threaded -target x86_64-linux --cache-dir .zig-cache --global-cache-dir .zig-cache/global)
for name in rattle_oracle rattle_bench; do
  "$zig" build-exe "$work/$name.zig" "${flags[@]}" -femit-bin="zig-out/helpers/$name"
done
"$zig" build-lib "$work/line.zig" -static -fcompiler-rt "${flags[@]}" -femit-bin=zig-out/helpers/line.a
