# Rattle renderer spike: result

December 2026, compared with ggccstatus 1.1.0. Research only: the Zig program is the one that ships, and nothing in it changed.

**It worked.** The whole status line is ported to Rattle, its output equals the Zig program's on everything tested, and AnTT accepted a proof that whatever `render` returns is one or two safe, bounded terminal lines. The proof does not say that the lines show the right data. Only the tests cover that.

## What was built

- `statusline/`: the pure part, which can neither panic nor hang. `render` turns structured status data into bytes and covers what `src/render.zig` does: every segment, all 16 truncation levels, one and two lines, four colour modes, ASCII mode, error markers and the fallback. `scan` reads Claude Code's JSON, and `flags` and `git` read the flags and git's files.
- `live/` and `ggccstatus/`: the program that Claude Code can run. It adds only system calls: standard input, environment, clock, the files that name the branch, and output. `ggccstatus.o3` is the same source, optimized.
- `render_frames/`, `ggccstatus_hooks/` and `bench_line/`: programs for the tests and the benchmark.

Rattle code 2,670 lines, specification 183, proofs 409. Linux on x86-64-v3 (AVX2) only.

## What was proved

For every `Status` value, of any text and numbers that its types allow, `render(&status)`:

1. **Is one line, or two, each ending in a newline** (`IsOutput`).
2. **Has only harmless content in each line** (`IsLine`). A small terminal model reads the bytes. It knows only UTF-8 and colour sequences (`ESC [ digits ; m`), and it counts anything else as unsafe. So a line has no other escape sequence, control character, stray newline, broken UTF-8, bidirectional override or other character of the unsafe table, and no colour sequence or character is cut short.
3. **Fits**: each line takes at most `available columns padding` columns, by the width table.
4. **Is at most 4,096 bytes.**
5. **Returns**: no panic, overflow or out-of-bounds index, and no endless loop (`#![total]`).

The JSON scanner, the flags and the git parsing are proved to return, for any input and without a panic. Every program here, the live one included, is proved free of undefined behaviour and panics. The proved build passed with no axioms, and nothing is marked `unproved` or `proved = False`.

Read `statusline/specs/Terminal.antt` (92 lines) and `Tables.antt` (21) to judge the claim. `Encoding.antt` and `proofs/` needn't be trusted.

## What was not proved

- **That the content is right.** A renderer that always printed an empty line would meet the contract.
- **That the JSON is read correctly**, or that flags and git's files are. The scanner has no contract about its result.
- **That Rattle and Zig agree.** That is tested, not proved.
- **Anything about the Zig renderer.**
- **That a style is switched off at the end of a line.** The private contract of `encode` has it, but the public one doesn't.
- **What a program writes.** The live program prints what `render` returns, but its `main` does IO, so it promises nothing about its output, or that it ends.
- **That real terminals behave like the model.** Its character tables are a trusted part of the specification.
- **Time, memory or side channels.** A verified program may still abort when it runs out of stack or heap.

## What it relies on

By Rattle's own threat model: AnTT's kernel, elaborator and cache; the front end that turns source into MIR, which is known to miscompile some programs silently; the semantics and the standard library's contracts; the x86-64-v3 and Linux 6.18 models (the tests ran on 7.0); the driver; the `rattle` executable, which is itself unverified; and Bazel. The proofs also assume that descriptors 0 to 2 are open at the start and that the program opens no special file. A `HEAD` that links to `/proc/self/mem` breaks the second: the program opens it for reading, as the Zig one does. The read fails, and no branch is shown. Rattle is an unmaintained preview with known soundness holes and no security audit.

## Checks that ran

| Check | Result |
|---|---|
| Compiler bootstrap from source | 2 h 41 min; stages 4 and 5 byte-identical |
| `bazel build //statusline //render_frames` | Passed |
| Golden files | 75 of 75 equal, byte for byte |
| Random frames against Zig, 12 seeds of 50,000 | 600,000 of 600,000 equal |
| Every code point, U+0000 to U+10FFFF, against Zig | All equal |
| 15 versions broken on purpose (`refuses.py`) | All refused; the unbroken copy builds |
| Malformed frames: 5,000 random and 4 by hand | All refused with status 2, no crash |
| Whole programs, Rattle against Zig, on random and damaged JSON, flags, environments and repositories (`compare_live.py`), both builds | 60,000 of 60,000 equal, but for the program's name in `--help` and `--version` |
| A relative `GIT_DIR` that makes the path too long (`../long_git_dir.sh`) | No branch, as in Zig |
| The repository's end-to-end suite on the proved programs, both builds (`e2e.py`) | 243 of 245 pass. The other two trigger a panic by a test hook, which Rattle's has not |
| A HEAD file that belongs to root | Never opened, by either program |
| Zig suite, `tools/test.sh` | 52 of 52 passed |

The proof also found a flaw in the port. The room left for a second line was `(ROOM - 1) - out.len()`, which underflows if the first line is exactly 4,080 bytes. The tests had all passed with it. I doubt that a real first line can get that long. It is fixed, and `refuses.py` keeps the old version as a case.

A review found another, which neither the proof nor the random runs had caught: with a relative `GIT_DIR` that makes the path too long, the port read `/HEAD` and could show that branch. It is fixed too, and `long_git_dir.sh` checks it. The proof doesn't cover it, because it says nothing about which branch is right.

The end-to-end suite ran without `GGCC_E2E_SUDO=1`, so its own checks of repositories that belong to another user did not run.

## Speed

The numbers are in [`../README.md`](../README.md). Rattle's pure work is slower than Zig's at least in part by design: the renderer builds a list of styled characters, and builds the line again after it has found the level that fits. It has not been profiled or tuned.

## Differences from Zig

- A line that still has more than 4,080 bytes at the last truncation level becomes empty, or `ggccstatus`. A line stops growing beyond 1,000,000 columns. No test reached either.
- `now` can't be negative. `--help` and `--version` name this as the Rattle experiment.
- `state-internal-panic` is the one golden file left out. It is a constant of Zig's panic handler, not a rendering.
- An automounted folder may be mounted when its branch is looked up. Zig asks Linux not to.
- There is no fallback line for a panic, because there is no panic.
- If whatever reads the output has already gone, Rattle's program exits with status 0. Zig's is ended by SIGPIPE.

It has not been run inside Claude Code itself, only the same command through `/bin/sh` with Claude Code's JSON.

## Run it again

`bash setup.sh WORKSPACE` builds the Rattle toolchain in a private folder: hours of work, about 20 GB of disk and 32 GiB of memory, nothing installed globally. It records the steps taken, but has not been run from start to finish. Then, in this folder:

```sh
source WORKSPACE/env.sh     # changes HOME and PATH, so use a separate shell
bazel build //statusline //render_frames //live //bench_line //bench_line:bench_line.o3 \
    //ggccstatus //ggccstatus:ggccstatus.o3 //ggccstatus_hooks //ggccstatus_hooks:ggccstatus_hooks.o3
python3 -I refuses.py "$W/refuses"        # a new folder, 3 to 6 minutes; delete it afterwards
bazel run //statusline:statusline.dev     # open goals while editing; gives no verdict
```

In an ordinary shell, in the repository's root:

```sh
bash tools/build.sh
R=experiments/rattle-renderer
python3 -I $R/differential.py $R/bazel-bin/render_frames/render_frames --random 50000 --seeds 1,2,3,4,5,6,7,8,9,10,11,12 --codepoints
bash experiments/long_git_dir.sh $R/bazel-bin/ggccstatus/ggccstatus $R/bazel-bin/ggccstatus/ggccstatus.o3
for o in "" .o3; do
  python3 -I $R/e2e.py $R/bazel-bin/ggccstatus/ggccstatus$o $R/bazel-bin/ggccstatus_hooks/ggccstatus_hooks$o
  python3 -I $R/compare_live.py $R/bazel-bin/ggccstatus_hooks/ggccstatus_hooks$o zig-out/bin/ggccstatus-testhooks --count 30000
done
```

Rattle is https://github.com/anthropics/rattle, commit `3237c1496bb7566637d2bacf51c67d8c984d4e56`.
