#!/bin/bash
# Run every unit, golden, truncation and mutation test with runtime safety on.
# Usage: tools/test.sh [extra zig test arguments]
set -euo pipefail
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
zig="$(bash tools/get-zig.sh)"
"$zig" test tests.zig -O ReleaseSafe --cache-dir .zig-cache --global-cache-dir .zig-cache/global "$@"
