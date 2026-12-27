# C, C++ and assembly status lines: result

December 2026, compared with ggccstatus 1.1.0. An experiment only: the Zig program is the one that ships, and nothing in it changed.

**It worked.** The whole Linux status line is ported three times, and the output of each equals the Zig program's on everything tested. The speed is in [`../README.md`](../README.md).

| File | What it is |
|---|---|
| `statusline.c` | C23 with GNU extensions, with the same functions in the same order as the Zig sources |
| `statusline.cpp` | C++23 as one would write it today: templates, `string_view`, `optional`, lambdas. No exceptions thrown and no allocation |
| `statusline.S` | x86-64 assembly for the GNU assembler, written by hand, not made from a compiler's output. SSE2 only |
| `system.h`, `start.c`, `help.inc` | System calls, program start and help text, shared by the C and C++ ports |
| `cross_check.c` | Runs all three and the Zig program's own code in one process, on random JSON, and compares |
| `mistakes.py` | Puts mistakes into the assembly and sees whether `cross_check.c` notices |

C and C++ are built twice: ordinarily, with the system's C library, and "static", with no library at all, which is how the Zig program is built. The assembly has only the second kind. All of them run on any x86-64 processor, as the Zig program does.

The assembly makes the line by the same method (build it, measure it, shorten it if it is too wide), but with shortcuts that the others don't have: it looks at 16 bytes of JSON at a time, copies plain ASCII text without looking at each character again, and uses tables instead of comparisons. So its speed is not only that of the language.

## Checks that ran

| Check | Result |
|---|---|
| Scan and render against the Zig code in one process, on random and damaged JSON, options, folders and branch names. Every buffer handed to them ends at forbidden memory; their own buffers don't | 4,000,000 of 4,000,000 lines equal in all three |
| Every Unicode character, as a branch, as a folder and as a JSON escape | All equal |
| C and C++ with the address and undefined-behaviour sanitizers, the same way | 600,000 of 600,000 equal, nothing reported |
| Whole programs against Zig, with random flags, environments and repositories | 70,000 of 70,000 equal: 10,000 for each of the five builds and for both sanitizer builds, but for the text of `--help` and `--version` |
| The repository's end-to-end suite, golden files included, on all five builds | 243 of 245 pass. The other two trigger a panic by a test hook, which these ports have not. It ran without `GGCC_E2E_SUDO=1`, so its own checks of repositories that belong to another user did not run |
| A HEAD that is a link to a file of root | Never opened, by any of the five |
| A relative `GIT_DIR` that makes the path too long (`../long_git_dir.sh`) | No branch, as in Zig, in the three static builds |
| Would the first two checks notice a mistake? `mistakes.py` puts 13 into the assembly, one at a time, in the reading of JSON and the making of the line | 12 noticed. The other, a lost rounding bit of numbers above 2^63, changes no line. Two were only noticed after the random input had been extended for them |

Three mistakes were found in the assembly, and none in C or C++. Two made it crash on empty text while it was being written. The third got past all of these checks and was found by reading: with a JSON key hundreds of letters long that starts like a known one, it read memory behind its table of keys. The program's line was right all the same, because it reads at most 64 KB of input. The random input now has such keys, and the checks above are from after the fix. The benchmarks are from before it. It made no difference to the speed: 1.05 µs for the work with and without it, and whole runs within 0.001 ms.

The other half of the program, which reads files, flags and the environment, is tested less well. Of 10 mistakes put into that half of the assembly, the whole-program comparison and the end-to-end suite noticed only two. They missed, for example, a removed check of who owns a repository. A review read that code in all three ports and compared 53,000 more runs aimed at it, with no difference.

The check with the file of root, the 10 mistakes and those 53,000 runs were done by hand and have no script here.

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
python3 -I experiments/c-cpp-assembly/mistakes.py
bash experiments/long_git_dir.sh $N/asm $N/c-static $N/cpp-static
for p in asm c-static cpp-static c cpp; do
  python3 -I experiments/rattle-renderer/e2e.py $N/$p $N/$p-hooks
done
for p in asm-hooks c-static-hooks cpp-static-hooks c-hooks cpp-hooks c-sanitize cpp-sanitize; do
  python3 -I experiments/rattle-renderer/compare_live.py $N/$p zig-out/bin/ggccstatus-testhooks --count 10000
done
```
