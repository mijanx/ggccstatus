#!/bin/bash
# Build the C, C++ and assembly ports into build/. Needs gcc and g++ (made with 15.2), and for the tests tools/build.sh first.
#   c, cpp                        an ordinary build: -O2, with the system's C library
#   c-static, cpp-static, asm     no C library and no loader, only system calls, as the Zig program is built
#   NAME-hooks                    the same with the tests' clock, GGCC_TEST_NOW
#   NAME-bench                    the pure work of one line, in a loop
#   c-sanitize, cpp-sanitize      with the address and undefined-behaviour sanitizers, and the tests' clock
#   check, check-sanitize         every port and the Zig program's own code in one process, compared
# All are for any x86-64 processor, as the Zig program is. CC and CXX choose other compilers.
set -euo pipefail
cd "$(dirname "$0")"; mkdir -p build; root=../..
c=(${CC:-gcc} -std=gnu23 -O2 -Wall -Wextra); cpp=(${CXX:-g++} -std=c++23 -O2 -Wall -Wextra)
bare=(-DNO_LIBC -U_FORTIFY_SOURCE -ffreestanding -fno-stack-protector -fcf-protection=none -fno-asynchronous-unwind-tables -fno-pie)
link=(${CC:-gcc} -no-pie -static -nostdlib -Wl,-z,noseparate-code,--build-id=none,-s)
asm=(gcc -c -x assembler-with-cpp)
sanitize=(-O1 -g -fsanitize=address,undefined -fno-sanitize-recover=all)

"${c[@]}" "${bare[@]}" -c start.c -o build/start.o
jobs=()  # each is waited for by its number: a plain "wait" hides a compile that failed
for kind in "" -hooks -bench; do
  case "$kind" in "") define=();; -hooks) define=(-DHOOKS);; -bench) define=(-DBENCH);; esac
  "${c[@]}" -s "${define[@]}" statusline.c -o "build/c$kind" & jobs+=($!)
  "${cpp[@]}" -s "${define[@]}" statusline.cpp -o "build/cpp$kind" & jobs+=($!)
  { "${c[@]}" "${bare[@]}" "${define[@]}" -c statusline.c -o "build/c-static$kind.o"
    "${link[@]}" "build/c-static$kind.o" build/start.o -o "build/c-static$kind"; } & jobs+=($!)
  { "${cpp[@]}" "${bare[@]}" -fno-exceptions -fno-rtti "${define[@]}" -c statusline.cpp -o "build/cpp-static$kind.o"
    "${link[@]}" "build/cpp-static$kind.o" build/start.o -o "build/cpp-static$kind"; } & jobs+=($!)
  { "${asm[@]}" "${define[@]}" statusline.S -o "build/asm$kind.o"
    "${link[@]}" "build/asm$kind.o" -o "build/asm$kind"; } & jobs+=($!)
done
"${c[@]}" "${sanitize[@]}" -DHOOKS statusline.c -o build/c-sanitize & jobs+=($!)
"${cpp[@]}" "${sanitize[@]}" -DHOOKS statusline.cpp -o build/cpp-sanitize & jobs+=($!)
for job in "${jobs[@]}"; do wait "$job"; done

bash "$root/experiments/zig-helpers/build.sh"  # every time, so that the ports are never compared with an older Zig program
"${asm[@]}" -DLIBRARY statusline.S -o build/check-asm.o
for kind in "" -sanitize; do
  [ -z "$kind" ] && extra=() || extra=("${sanitize[@]}")
  "${c[@]}" "${extra[@]}" -DNO_MAIN -Dprogram=program_c -c statusline.c -o "build/check-c$kind.o"
  "${cpp[@]}" "${extra[@]}" -DNO_MAIN -Dprogram=program_cpp -c statusline.cpp -o "build/check-cpp$kind.o"
  "${c[@]}" "${extra[@]}" -fno-pie -Wno-missing-field-initializers -DNO_MAIN -c cross_check.c -o "build/check-main$kind.o"
  "${cpp[@]}" "${extra[@]}" -no-pie build/check-{main,c,cpp}"$kind.o" build/check-asm.o "$root/zig-out/helpers/line.a" -lm -o "build/check$kind"
done
