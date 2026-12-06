#!/bin/bash
# Build ggccstatus.
# Usage: tools/build.sh [target ...]     targets: x86_64-windows aarch64-windows x86_64-linux aarch64-linux
# With no arguments, builds for the host. Output: zig-out/bin/ggccstatus-<target>[.exe], plus
# zig-out/bin/ggccstatus-testhooks[.exe] for the host and ggccstatus-testhooks-<target> for every
# other Linux target named (used only by tools/e2e.py).
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
zig="$(bash tools/get-zig.sh)"

case "$(uname -s)-$(uname -m)" in
  MINGW*-x86_64|MSYS*-x86_64) host="x86_64-windows" ;;
  MINGW*-aarch64|MSYS*-aarch64) host="aarch64-windows" ;;
  Linux-x86_64) host="x86_64-linux" ;;
  Linux-aarch64) host="aarch64-linux" ;;
  *) echo "unsupported host" >&2; exit 1 ;;
esac
[ "$#" -gt 0 ] || set -- "$host"

flags=(-O ReleaseSafe -fstrip -fsingle-threaded --cache-dir .zig-cache --global-cache-dir .zig-cache/global)
mkdir -p zig-out/bin
for target in "$@"; do
  case "$target" in
    x86_64-windows|aarch64-windows|x86_64-linux|aarch64-linux) ;;
    *) echo "unknown target: $target" >&2; exit 1 ;;
  esac
  ext=""; case "$target" in *windows) ext=".exe" ;; esac
  "$zig" build-exe src/main.zig "${flags[@]}" -target "$target" -femit-bin="zig-out/bin/ggccstatus-$target$ext"
  echo "zig-out/bin/ggccstatus-$target$ext"
done
ext=""; case "$host" in *windows) ext=".exe" ;; esac
"$zig" build-exe src/main_testhooks.zig "${flags[@]}" -target "$host" -femit-bin="zig-out/bin/ggccstatus-testhooks$ext"
echo "zig-out/bin/ggccstatus-testhooks$ext"
# On a Linux host, another Linux target can be tested under an emulator (tools/e2e.py,
# GGCC_E2E_RUNNER), which needs its own test-hooks binary. Never released.
for target in "$@"; do
  case "$host-$target" in
    *-"$host") ;;
    *linux-*linux)
      "$zig" build-exe src/main_testhooks.zig "${flags[@]}" -target "$target" -femit-bin="zig-out/bin/ggccstatus-testhooks-$target"
      echo "zig-out/bin/ggccstatus-testhooks-$target" ;;
  esac
done
