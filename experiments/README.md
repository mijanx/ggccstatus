# Experiments: the status line in Rattle and in Blood

ggccstatus is written in Zig, and that is the only version that ships. This folder holds two complete ports of its Linux version, made to compare the languages. Neither is meant for everyday use.

| Folder | What it is |
|---|---|
| [`rattle-renderer/`](rattle-renderer/RESULT.md) | [Rattle](https://github.com/anthropics/rattle), a Rust-like research language with proofs. It is proved that the renderer returns only bounded, safe terminal lines and never panics |
| [`blood-statusline/`](blood-statusline/RESULT.md) | [Blood](https://github.com/anomalyco/blood) 0.0.22, which calls itself "early pre-alpha". Nothing is proved |
| `long_git_dir.sh`, `bench.sh` | A check of one rare case, and the benchmark |
| `zig-helpers/` | Zig programs that the ports are tested and timed against |
| `results/` | The raw numbers behind this page |

Both ports follow ggccstatus 1.1.0. Their output equalled the Zig program's on all 130,000 random whole-program runs (60,000 Rattle, 70,000 Blood), but for the program's name in `--help` and `--version`. Each passes 243 of the 245 end-to-end checks. The other two trigger a panic by a test hook that the ports don't have.

## Speed

Two rounds of 10,000 interleaved runs of each program on 25 December 2026, on an AMD Ryzen AI Max+ 395 with Linux 7.0. These are the medians of round 1, with the working directory in a git repository. Every time in round 2 was within 0.01 ms.

| | Through `/bin/sh` | Run directly | CPU time | Peak memory | Size | Only the work |
|---|---|---|---|---|---|---|
| An executable that does nothing | 0.41 ms | 0.10 ms | 0.07 ms | 16 KB | 2 KB | |
| Zig (ggccstatus) | 0.45 ms | 0.14 ms | 0.12 ms | 172 KB | 59 KB | 4.0 µs |
| Rattle | 0.50 ms | 0.19 ms | 0.17 ms | 336 KB | 189 KB | 10.7 µs |
| Blood, static | 0.51 ms | 0.20 ms | 0.18 ms | 264 KB | 212 KB | 5.1 µs |
| Blood, default build | 0.68 ms | 0.35 ms | 0.34 ms | 2,120 KB | 174 KB | 3.0 µs |

"Only the work" is the CPU time of JSON in and line out, 60,000 times in one process, median of 20 turns.

The builds differ. Zig's is the release build (`ReleaseSafe`), for any x86-64 processor. Both ports are compiled for x86-64-v3 (AVX2), so they need a newer one. It matters most in the last column: compiled for this very machine, Zig took 3.7 µs there instead of 4.0. In the other columns the work is too short for it to show.

- **Nearly all of the time is starting a process.** The work itself is about a hundredth of a millisecond at most, so it hardly shows in the other columns.
- **Blood's default build** does the work fastest, but loads the system's C library at every start, which costs more than it gains. The static build is linked with musl, `-O3` and LTO. Its work is slower than the default build's; why has not been examined.
- **Rattle** is its optimized build (`.o3`). Its port draws the line in another way than the other two, so its last column says less about the language.
- **With no repository and 40 folders to search**, the order is the same: Zig 0.48 ms, Rattle and static Blood 0.54 ms, default Blood 0.71 ms, through `/bin/sh`.

The machine was also doing other work (load about 12 on 32 threads), so compare the rows rather than rely on the absolute times.

After these rounds, a [bug](rattle-renderer/RESULT.md#checks-that-ran) in the Rattle port was fixed, in a case that the benchmark doesn't reach. Two more rounds with the fixed program are in `results/after-fix/`. The machine was much busier then (load about 48), so every time is longer, but the order is the same and so, nearly, are the differences from Zig: through `/bin/sh`, 0.05 ms for Rattle, 0.07 ms for static Blood and 0.23 ms for default Blood, against 0.05, 0.06 and 0.23 ms in the table's rounds.

## Run it again

Linux on x86-64-v3 (AVX2) only. Each port's `RESULT.md` says how to get its toolchain and build it. Then, in the repository's root:

```sh
bash tools/build.sh && bash tools/build-spike.sh && bash experiments/zig-helpers/build.sh
bash experiments/bench.sh OUTPUT_FOLDER     # about 3 minutes; RUNS and TURNS change the counts
```
