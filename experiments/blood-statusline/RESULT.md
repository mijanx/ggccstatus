# Blood status line: result

December 2026, compared with ggccstatus 1.1.0. An experiment only: the Zig program is the one that ships, and nothing in it changed.

**It worked.** The whole Linux status line is ported to [Blood](https://github.com/anomalyco/blood) 0.0.22, and its output equals the Zig program's on everything tested. The speed is in [`../README.md`](../README.md).

Blood calls itself "early pre-alpha". Its ownership checker has known gaps and, unlike the Rattle port, nothing here is proved.

## Checks that ran

| Check | Result |
|---|---|
| Whole programs against Zig, on random and damaged JSON, flags, environments and repositories | 70,000 of 70,000 equal, in three builds, but for the program's name in `--help` and `--version` |
| A relative `GIT_DIR` that makes the path too long (`../long_git_dir.sh`) | No branch, as in Zig |
| 10,000 of those with AddressSanitizer | No memory error |
| The repository's end-to-end suite, golden files included, on both builds | 243 of 245 pass. The other two trigger a panic by a test hook, which this port has not. It ran without `GGCC_E2E_SUDO=1`, so its own checks of repositories that belong to another user did not run |
| A HEAD file that belongs to root | Never opened |

## Differences from Zig

- If a safety check fails, a Blood program stops with a non-zero status, and Claude Code would show no line. Zig prints `ggccstatus !panic`. No test made that happen.
- An automounted folder may be mounted when its branch is looked up. Zig asks Linux not to.
- `--help` and `--version` name this as the Blood experiment. Linux on x86-64-v3 (AVX2) only.
- It has not been run inside Claude Code itself, only through `/bin/sh` with Claude Code's JSON.

## Run it again

Unpack `blood-0.0.22-linux-x86_64.tar.gz` from the project's releases, after checking its published checksum, and Ubuntu's `musl-dev` package. Neither has to be installed. Then write a shell file, `ENV_FILE`, that sets:

- `PATH`, to find `blood`, and `BLOOD_HOME`
- `BLOOD_MUSL_SYSROOT`, the folder that `musl-dev` was unpacked in
- `HOME`, a new folder, if Blood should write nothing in yours

In the repository's root:

```sh
bash tools/build.sh
B=experiments/blood-statusline
bash $B/build.sh ENV_FILE
bash experiments/long_git_dir.sh $B/build/static
python3 -I experiments/rattle-renderer/e2e.py $B/build/static $B/build/static-hooks
python3 -I experiments/rattle-renderer/e2e.py $B/build/ggccstatus $B/build/hooks
for p in static-hooks hooks hooks-asan; do      # the last one ran 10,000 times for the table above
  python3 -I experiments/rattle-renderer/compare_live.py $B/build/$p zig-out/bin/ggccstatus-testhooks --count 30000
done
```
