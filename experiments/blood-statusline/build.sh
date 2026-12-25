#!/bin/bash
# Build the Blood port into build/. Usage: build.sh ENV_FILE
# ENV_FILE is a shell file that puts `blood` on PATH and sets BLOOD_MUSL_SYSROOT.
#   ggccstatus, hooks, bench                 a plain `blood build`, which links to the system's C library
#   static, static-hooks, static-bench       static, with musl, -O3 and LTO
#   hooks-asan                               with AddressSanitizer, for the tests
set -euo pipefail
source "$1"; cd "$(dirname "$0")"; mkdir -p build
b() { blood build "ggcc.$1" "${@:3}" -o "build/$2"; }
static=(--target x86_64-linux-musl --opt 3 --lto full)
blood check
b main ggccstatus; b hooks.main hooks; b bench.main bench
b main static "${static[@]}"; b hooks.main static-hooks "${static[@]}"; b bench.main static-bench "${static[@]}"
b hooks.main hooks-asan --asan
