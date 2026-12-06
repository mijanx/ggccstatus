#!/bin/bash
# Linux gates for a built ggccstatus binary (PLAN.md section 4, rules 1 and 2). Used by CI, by the
# release workflow on the exact binaries it publishes, and by tools/bench-linux.sh on a developer
# machine.
#
#   tools/linux-gates.sh <binary> <output directory>
#
# 1. The binary is statically linked.
# 2. One traced render in each of a dozen scenarios (tools/linux-gates.py) makes no system call
#    outside a short allowlist (no network, no second process), and examines no file other than
#    .git and HEAD.
# Writes every scenario's payload, trace, output and per-call counts into the output directory.
#
# Needs file, ldd, strace and python3. In CI (CI=true) a missing strace is installed with apt;
# anywhere else the script stops and names what is missing instead of installing anything.
set -euo pipefail
[ "$#" -eq 2 ] || { echo "usage: tools/linux-gates.sh <binary> <output directory>" >&2; exit 2; }
bin="$(realpath "$1")"
mkdir -p "$2"
out="$(realpath "$2")"
cd "$(dirname "$0")/.."

if ! command -v strace >/dev/null && [ "${CI:-}" = "true" ]; then
  sudo apt-get update -q && sudo apt-get install -y -q strace
fi
missing=""
for tool in file ldd strace python3; do command -v "$tool" >/dev/null || missing="$missing $tool"; done
if [ -n "$missing" ]; then echo "missing tools:$missing (on Debian or Ubuntu: sudo apt-get install strace file)" >&2; exit 1; fi

file "$bin" | tee "$out/file.txt"
deps="$(ldd "$bin" 2>&1 || true)"
case "$deps" in *'=>'*) echo "$bin is dynamically linked: $deps"; exit 1 ;; esac

python3 -I tools/linux-gates.py "$bin" "$out"
echo "linux gates passed for $bin"
