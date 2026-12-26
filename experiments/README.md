# Experiments: the status line in other languages

ggccstatus is written in Zig, and that is the only version that ships. This folder holds five complete ports of its Linux version, made to compare the languages. None is meant for everyday use.

| Folder | What it is |
|---|---|
| [`c-cpp-assembly/`](c-cpp-assembly/RESULT.md) | C, C++ and hand-written x86-64 assembly |
| [`rattle-renderer/`](rattle-renderer/RESULT.md) | [Rattle](https://github.com/anthropics/rattle), a Rust-like research language with proofs. It is proved that the renderer returns only bounded, safe terminal lines and never panics |
| [`blood-statusline/`](blood-statusline/RESULT.md) | [Blood](https://github.com/anomalyco/blood) 0.0.22, which calls itself "early pre-alpha". Nothing is proved |
| `long_git_dir.sh`, `bench.sh` | A check of one rare case, and the benchmark |
| `zig-helpers/` | Zig programs that the ports are tested and timed against |
| `results/` | The raw numbers behind this page |

All follow ggccstatus 1.1.0. Their output equalled the Zig program's on all 200,000 random whole-program runs (70,000 for C, C++ and assembly together, 60,000 for Rattle, 70,000 for Blood), but for the text of `--help` and `--version`. Each passes 243 of the 245 end-to-end checks. The other two trigger a panic by a test hook that the ports don't have.

## Speed

10,000 interleaved runs of each program on 26 December 2026, on an AMD Ryzen AI Max+ 395 with Linux 7.0. These are medians, with the working directory in a git repository.

| | Through `/bin/sh` | Run directly | CPU time | Peak memory | Size | Only the work |
|---|---|---|---|---|---|---|
| An executable that does nothing | 0.50 ms | 0.15 ms | 0.07 ms | 16 KB | 2 KB | |
| Assembly | 0.49 ms | 0.15 ms | 0.08 ms | 40 KB | 14 KB | 1.2 µs |
| C, static | 0.50 ms | 0.15 ms | 0.09 ms | 64 KB | 30 KB | 5.8 µs |
| C++, static | 0.51 ms | 0.16 ms | 0.09 ms | 72 KB | 42 KB | 4.3 µs |
| **Zig (ggccstatus)** | 0.55 ms | 0.19 ms | 0.12 ms | 172 KB | 59 KB | 5.7 µs |
| Rattle | 0.66 ms | 0.30 ms | 0.18 ms | 336 KB | 189 KB | 16.9 µs |
| Blood, static | 0.66 ms | 0.29 ms | 0.19 ms | 264 KB | 212 KB | 6.7 µs |
| C, ordinary build | 0.68 ms | 0.37 ms | 0.28 ms | 1,600 KB | 42 KB | 5.2 µs |
| Blood, default build | 0.80 ms | 0.46 ms | 0.35 ms | 2,056 KB | 174 KB | 5.0 µs |
| C++, ordinary build | 1.45 ms | 1.10 ms | 0.87 ms | 3,824 KB | 58 KB | 4.2 µs |

"Only the work" is the CPU time of JSON in and line out, 60,000 times in one process, median of 20 turns. The raw numbers are in `results/with-c-cpp-assembly/round-1`. The assembly was timed before a [mistake](c-cpp-assembly/RESULT.md#checks-that-ran) in it was fixed, which did not change its speed.

**The machine was very busy** (load about 45 on 32 threads), so every time is longer than on a quiet one, and a hundredth of a millisecond between two rows means nothing: that is how the assembly can seem faster than a program that does nothing. The last column varied from turn to turn, for Zig from 4.9 to 7.6 µs. In a second round of 3,000 runs, the differences from Zig in the first column were within 0.02 ms of these, but for ordinary C++ (0.05 ms).

- **Nearly all of the time is starting a process.** The work itself is less than 0.02 ms, and for most ports about 0.005 ms.
- **What a program loads at its start matters more than its language.** The three fastest ports and Zig load nothing. The ordinary C and C++ builds have the same source as the static ones, but load the system's libraries at every start. For C++ that is its own library too, only because the compiler prepares for exceptions that this program never throws: with `-fno-exceptions` it took 0.64 ms through `/bin/sh` instead of 1.05, about the same as C (0.62), in a separate test.
- **Assembly does the work about five times as fast as Zig**, which saves 0.005 ms a line. Part of it is shortcuts that the other ports don't have; how much was not measured. It took 2,700 lines, against about 1,000 for C or C++.
- **The compiler matters as much as the language.** In a separate comparison (`c-cpp-assembly/variants.sh`, `results/with-c-cpp-assembly/variants.txt`), C took 5.0 µs with GCC and 3.8 with Clang, both with `-O2`, and C++ from 2.8 to 4.2.
- **Zig's safety checks cost about a tenth of the work**: 5.4 µs with them, as it ships, and 4.9 without, in the same separate comparison. C, C++ and assembly have no such checks.
- **Rattle** is its optimized build (`.o3`). Its port draws the line in another way than the others, so its last column says less about the language.
- **Blood's default build** loads the system's C library at every start. The static one is linked with musl, `-O3` and LTO.
- **With no repository and 40 folders to search**, the order is nearly the same: assembly 0.51 ms, static C 0.52 ms, static C++ 0.53 ms, Zig 0.55 ms, Rattle and static Blood 0.67 ms, C 0.69 ms, default Blood 0.79 ms, C++ 1.41 ms, through `/bin/sh`.

The targets differ too. Rattle and Blood are compiled for x86-64-v3 (AVX2), so they need a newer processor; the others run on any x86-64. It hardly matters here: compiled for x86-64-v3, Zig took 5.3 µs for the work instead of 5.4.

Earlier rounds, before there were C, C++ and assembly ports, are in `results/round-1` and `round-2`, and in `results/after-fix/` after a [bug](rattle-renderer/RESULT.md#checks-that-ran) in the Rattle port was fixed. The machine was less busy in the first two (load about 12), and Zig took 0.45 ms through `/bin/sh`, Rattle 0.50 ms and Blood 0.51 and 0.68 ms.

## Run it again

Linux on x86-64 only, and x86-64-v3 (AVX2) for Rattle and Blood. Each folder's `RESULT.md` says how to get its toolchain and build it. Then, in the repository's root:

```sh
bash tools/build.sh && bash tools/build-spike.sh
bash experiments/c-cpp-assembly/build.sh    # and zig-helpers/build.sh, which it calls
bash experiments/bench.sh OUTPUT_FOLDER     # 10 minutes or more; RUNS and TURNS change the counts
```
