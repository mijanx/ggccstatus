#!/bin/bash
# Build the startup spike (spike/) and the empty baseline for one target (default: the host).
# Usage: tools/build-spike.sh [target]      e.g. x86_64-windows, x86_64-linux, aarch64-linux
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
zig="$(bash tools/get-zig.sh)"

target="${1:-}"
if [ -z "$target" ]; then
  case "$(uname -s)-$(uname -m)" in
    MINGW*-x86_64|MSYS*-x86_64) target="x86_64-windows" ;;
    MINGW*-aarch64|MSYS*-aarch64) target="aarch64-windows" ;;
    Linux-x86_64) target="x86_64-linux" ;;
    Linux-aarch64) target="aarch64-linux" ;;
    *) echo "unsupported host" >&2; exit 1 ;;
  esac
fi
ext=""
case "$target" in *windows) ext=".exe" ;; esac

mkdir -p zig-out/spike
for name in spike empty; do
  "$zig" build-exe "spike/$name.zig" -O ReleaseSafe -fstrip -fsingle-threaded -target "$target" \
    --cache-dir .zig-cache --global-cache-dir .zig-cache/global \
    -femit-bin="zig-out/spike/$name-$target$ext"
  echo "zig-out/spike/$name-$target$ext"
done

# Linux only: the helper bench/bench.py uses to read a candidate's own CPU time and peak memory,
# and the program CI uses to check that helper's peak-memory figure against a known page count.
case "$target" in *linux)
  for name in rusage pages; do
    "$zig" build-exe "spike/$name.zig" -O ReleaseSafe -fstrip -fsingle-threaded -target "$target" \
      --cache-dir .zig-cache --global-cache-dir .zig-cache/global \
      -femit-bin="zig-out/spike/$name-$target"
    echo "zig-out/spike/$name-$target"
  done ;;
esac
