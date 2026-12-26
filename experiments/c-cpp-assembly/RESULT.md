# C, C++ and assembly status lines: result

December 2026, compared with ggccstatus 1.1.0. An experiment only: the Zig program is the one that ships, and nothing in it changed.

**It worked.** The whole Linux status line is ported three times, and the output of each equals the Zig program's on everything tested. The speed is in [`../README.md`](../README.md).

| File | What it is |
|---|---|
| `statusline.c` | C23, with the same functions in the same order as the Zig sources |
| `statusline.cpp` | C++23 as one would write it today: templates, `string_view`, `optional`, lambdas. No exceptions thrown and no allocation |
| `statusline.S` | x86-64 assembly for the GNU assembler, written by hand, not made from a compiler's output. SSE2 only |
| `system.h`, `start.c`, `help.inc` | System calls, program start and help text, shared by the C and C++ ports |
| `cross_check.c` | Runs all three and the Zig program's own code in one process, on random JSON, and compares |

C and C++ are built twice: ordinarily, with the system's C library, and "static", with no library at all, which is how the Zig program is built. The assembly has only the second kind. All of them run on any x86-64 processor, as the Zig program does.

The assembly makes the line by the same method (build it, measure it, shorten it if it is too wide), but with shortcuts that the others don't have: it looks at 16 bytes of JSON at a time, copies plain ASCII text without looking at each character again, and uses tables instead of comparisons. So its speed is not only that of the language.

## Checks that ran

| Check | Result |
|---|---|
| Scan and render against the Zig code in one process, on random and damaged JSON, options, folders and branch names. Every buffer ends at forbidden memory | 4,000,000 of 4,000,000 lines equal in all three |
| Every Unicode character, as a branch, as a folder and as a JSON escape | All equal |
| C and C++ with the address and undefined-behaviour sanitizers, the same way | 600,000 of 600,000 equal, nothing reported |
| Whole programs against Zig, with random flags, environments and repositories | 70,000 of 70,000 equal: 10,000 for each of the five builds and for both sanitizer builds, but for the program's name in `--help` and `--version` |
| The repository's end-to-end suite, golden files included, on all five builds | 243 of 245 pass. The other two trigger a panic by a test hook, which these ports have not. It ran without `GGCC_E2E_SUDO=1`, so its own checks of repositories that belong to another user did not run |
| A HEAD file that belongs to root | Never opened, by any of the five |
| A relative `GIT_DIR` that makes the path too long (`../long_git_dir.sh`) | No branch, as in Zig, in the three static builds |
| Would the comparison notice a mistake? 12 were put into the assembly on purpose | 11 noticed. The twelfth, a lost rounding bit of numbers above 2^63, changes no line. One was only noticed after the random input had been extended for it |

Two mistakes were found in the assembly while it was written, and none in C or C++. Both made it crash on empty text.

## Differences from Zig

- **Nothing checks bounds at run time.** A mistake that no test found would read or write the wrong memory, or crash, and Claude Code would show no line. Zig prints `ggccstatus !panic`. The assembly relies on a calculation, in its first lines, that a line can't outgrow its buffer.
- `--help` and `--version` name the experiment. Linux on x86-64 only.
- None has been run inside Claude Code itself, only through `/bin/sh` with Claude Code's JSON.

## Run it again

Needs `gcc` and `g++` (15.2 here); `variants.sh`, which compares compilers, also needs `clang` (21.1). In the repository's root:

```sh
bash tools/build.sh
N=experiments/c-cpp-assembly/build
bash experiments/c-cpp-assembly/build.sh
$N/check random 1 500000                  # a seed and a count; also check-sanitize
$N/check codepoints 0 0x110000
bash experiments/long_git_dir.sh $N/asm $N/c-static $N/cpp-static
for p in asm c-static cpp-static c cpp; do
  python3 -I experiments/rattle-renderer/e2e.py $N/$p $N/$p-hooks
  python3 -I experiments/rattle-renderer/compare_live.py $N/$p-hooks zig-out/bin/ggccstatus-testhooks --count 10000
done
```
