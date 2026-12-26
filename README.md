# ggccstatus

A status line for [Claude Code](https://code.claude.com/docs/en/statusline) that costs as close to nothing as a separate process can.

![Example status line: context 39%, 5-hour usage 62% with pace +14% and 2h36m to reset, weekly usage 41% with pace -15% and 3d2h to reset, model Fable 5.2 medium, directory ~\source\ggccstatus, branch main, +321 -50 lines, 54m session](docs/statusline.svg)

It shows how full the context window is, how much of the 5-hour and weekly limits is used and when each resets, a pace marker for each window (`▲+14%` when usage is running ahead of an even burn, `▼-15%` when it is behind), the model and effort level, the working directory, the git branch, lines changed, session time and the Claude Code version.

## What it does not do

- No network access and no credentials. Usage comes only from the JSON Claude Code passes on stdin.
- No subprocesses. The git branch is read from `.git/HEAD` directly.
- No config file, no cache, no state. It writes nothing but its one line.

On Linux, CI traces a render in fourteen situations (inside and outside a repository, worktrees, bad input, a terminal, a non-blocking stdin and more) and fails the build if the program makes any system call outside a short allowlist, opens anything but `.git` and `HEAD`, opens anything for writing or writes anywhere but stdout. A textual check of the source adds a tripwire for code no trace reaches: outside the tests, only one file may name the operating system's interface, and only for those calls. It catches the ordinary spellings and every evasive one tried so far, but a text check cannot prove it; the traces are the enforcement. On Windows the binary imports `kernel32.dll` and nothing else.

## Speed

Measured on Windows 11 through Git Bash, the way Claude Code runs it, 1000 interleaved runs:

| | Median per render | CPU | Peak memory | Size |
|---|---|---|---|---|
| An executable that does nothing | 32.5 ms | 8.0 M cycles | 3.3 MB | 3 KB |
| ggccstatus | 32.7 ms | 8.2 M cycles | 3.5 MB | 118 KB |

About 28 ms of that is Git Bash starting (the difference between running through it and running directly), which no status line program can avoid. Run directly, ggccstatus takes about 5 ms on Windows.

On Linux (Ubuntu 26.04 on an AMD Ryzen AI Max+ 395, through `/bin/sh`, 1000 interleaved runs, working directory in a git repository; measured while the machine was busy with other work, so the absolute times vary from run to run; in the three runs made, the difference from the do-nothing executable stayed between 0.04 and 0.06 ms):

| | Median per render | Run directly | CPU time | Peak memory | Size |
|---|---|---|---|---|---|
| An executable that does nothing | 0.40 ms | 0.10 ms | 0.07 ms | 20 KB | 2 KB |
| ggccstatus | 0.46 ms | 0.14 ms | 0.11 ms | 172 KB | 59 KB |

### Compared with ports to other languages

As an experiment, the Linux version was also ported to C, C++, hand-written assembly and two new languages, [Rattle](https://github.com/anthropics/rattle) and [Blood](https://github.com/anomalyco/blood). Every port printed the same line as ggccstatus on every random input tried. The Rattle and Blood ports are compiled for newer processors (x86-64-v3), the others for any x86-64. Same machine as above, 10,000 interleaved runs of each on version 1.1.0. The machine was very busy this time, so compare the rows and not with the tables above:

| | Median per render | Run directly | CPU time | Peak memory | Size |
|---|---|---|---|---|---|
| An executable that does nothing | 0.50 ms | 0.15 ms | 0.07 ms | 16 KB | 2 KB |
| Assembly port | 0.49 ms | 0.15 ms | 0.08 ms | 40 KB | 14 KB |
| C port, static | 0.50 ms | 0.15 ms | 0.09 ms | 64 KB | 30 KB |
| C++ port, static | 0.51 ms | 0.16 ms | 0.09 ms | 72 KB | 42 KB |
| **ggccstatus (Zig)** | 0.55 ms | 0.19 ms | 0.12 ms | 172 KB | 59 KB |
| Rattle port | 0.66 ms | 0.30 ms | 0.18 ms | 336 KB | 189 KB |
| Blood port, static | 0.66 ms | 0.29 ms | 0.19 ms | 264 KB | 212 KB |
| C port, ordinary build | 0.68 ms | 0.37 ms | 0.28 ms | 1,600 KB | 42 KB |
| Blood port, default build | 0.80 ms | 0.46 ms | 0.35 ms | 2,056 KB | 174 KB |
| C++ port, ordinary build | 1.45 ms | 1.10 ms | 0.87 ms | 3,824 KB | 58 KB |

Most of the difference is in starting the program, above all in the system libraries that it loads. The C, C++ and assembly ports have no safety checks at run time; ggccstatus does, and shows `!panic` instead of nothing if one fails. The ports are experiments and are not released; [`experiments/`](experiments/README.md) has their code, what was checked and how to repeat this.

The full numbers are in `bench/results/` and the method in `bench/bench.py`; `bash tools/bench-linux.sh` repeats the Linux measurement on your machine.

## Install

1. Download the binary for your platform from the release page, or build it yourself (below). Version 1.1.0 changes the pace marker, and on Linux it also fixes two bugs in 1.0.0 (see Changes). The release files are `ggccstatus-x86_64-windows.exe`, `ggccstatus-aarch64-windows.exe`, `ggccstatus-x86_64-linux`, `ggccstatus-aarch64-linux` and `SHA256SUMS`. To check a download: `sha256sum -c --ignore-missing SHA256SUMS`. The checksum file comes from the same page as the binaries, so it detects a damaged download, not a tampered release.
2. Copy it to a path without spaces under a short name, for example `~/.local/bin/ggccstatus` or `C:/Users/you/.local/bin/ggccstatus.exe`. On Linux, make it executable: `chmod +x ~/.local/bin/ggccstatus`.
3. Make a copy of `~/.claude/settings.json` (for going back), then add this to it:

```json
"statusLine": {
  "type": "command",
  "command": "C:/Users/you/.local/bin/ggccstatus.exe",
  "padding": 0,
  "refreshInterval": 60
}
```

On Windows use forward slashes: Claude Code runs the command through Git Bash, which eats backslashes. On Linux the command is just the path:

```json
"statusLine": {
  "type": "command",
  "command": "/home/you/.local/bin/ggccstatus",
  "padding": 0,
  "refreshInterval": 60
}
```

An absolute path works whatever shell runs the command; `~/.local/bin/ggccstatus` relies on that shell expanding `~`. On Linux the git reader needs kernel 4.11 or later (for `statx`); on older kernels, and in sandboxes that block `statx`, no branch is shown.

`refreshInterval` keeps the reset countdowns moving while a session is idle; 60 seconds is enough because they are shown to the minute.

Windows may warn about an unsigned download the first time. The binaries are not code-signed; building from source avoids the question. The x86_64 binaries are tested on every change. The aarch64 Linux binary is run through the end-to-end tests under qemu emulation, and the aarch64 Windows binary is built and checked; neither has been run on aarch64 hardware.

## Options

Options go on the command line in `settings.json`. There is no config file.

| Flag | Values | Default |
|---|---|---|
| `--lines` | `1`, `2` | `1` |
| `--color` | `auto`, `16`, `256`, `true`, `none` | `auto` |
| `--segments` | `+`-separated list of `ctx 5h 7d model effort profile cwd branch lines elapsed version` | all |
| `--bar` | `0`, `4` to `16` cells | `8` |
| `--ascii` | | off |
| `--padding` | `0` to `8`; set it to the same value as `padding` in the setting | `0` |
| `--no-git` | | off |
| `--version`, `--help` | | |

Example: `"command": "C:/Users/you/.local/bin/ggccstatus.exe --lines=2 --bar=12"`.

Flag values use only letters, digits and `_ . + -`, so the same command works through Git Bash and PowerShell. `NO_COLOR` is honoured. Run from a terminal, with nothing piped to it, the program prints the help text.

## Reading the line

- `ctx` is how close the conversation is to auto-compaction. `–` means Claude Code has not reported it yet (the first second of a session).
- `5h` and `7d` are the subscription limits. They are missing for the first second of a session, after a window resets until the next reply, and always for API-key accounts, because Claude Code does not send them then.
- `▲+14%` after a percentage means usage is 14 points ahead of an even burn through that window: from `▲+1%` up, at this rate the limit runs out before it resets. It is dim from 0 to 4, yellow from 5 and red from 20. `▼-15%` means 15 points behind an even burn, which is headroom; it is green. With `--ascii` the arrows are `^` and `v`. The marker is shown whenever the window has a plausible reset time, except on a terminal too narrow for it.
- `profile` names the Claude configuration directory when `CLAUDE_CONFIG_DIR` points somewhere other than `~/.claude`: its last part, without a leading `.claude-`.
- Percentages are green below 50, yellow from 50 and red from 80.
- On a narrow terminal, segments are dropped in a fixed order; the three percentages are kept down to 15 columns, and below that the line is cut.
- `!json` means stdin was not usable JSON, `!flag` an unknown or invalid flag, `!panic` an internal error. Input beyond 64 KiB is ignored. The program exits 0 in all of these cases so that the line is never blanked; only a signal can end it otherwise (on Linux, SIGPIPE when whatever reads its output has already gone, when nothing would be shown anyway).

## Git branch

When Claude Code reports a worktree branch on stdin, that branch is shown and no file is read, even with `--no-git`. Otherwise the branch is found by reading `.git` and `HEAD`, never by running git: the reader starts in the working directory and checks it and up to 31 of its parents, and honours `GIT_DIR` and `GIT_CEILING_DIRECTORIES`. A detached `HEAD` shows the first 7 characters of the commit. To keep that safe in an untrusted checkout, the reader refuses network and device paths, a `HEAD` larger than 512 bytes or a `.git` file larger than a kilobyte, repositories owned by another user (Linux), and symlinks or junctions in place of `.git` or `HEAD` (Windows).

On Linux `HEAD` itself must be yours too: after `sudo git switch` it is root's, and the branch disappears until ownership is restored. A repository used under a different user id (a container's root over a bind mount) shows no branch either.

It is not a sandbox. A symlink in the middle of a path is still followed by the operating system, and on Linux a symlinked `.git` or `HEAD` that points at one of your own files is followed. Someone who can write to a directory on the path (a shared group-writable directory, or a project under `/tmp`) and wins a race can make the program open, though never read, a file or device you have access to. A working directory on a network mount whose server has gone away can stall the lookup. Where the reader looks is decided in `src/git.zig`, and what it may open in `src/os.zig`. `--no-git` turns the lookup off entirely.

## Build from source

Needs bash, curl, sha256sum and unzip (Windows, under Git Bash) or tar with xz (Linux). The script downloads Zig 0.17.1 into `.toolchain/` and verifies its SHA-256 before use.

```sh
bash tools/build.sh                 # the host
bash tools/build.sh x86_64-linux    # or: aarch64-linux x86_64-windows aarch64-windows
bash tools/test.sh                  # unit, golden and mutation tests
python3 -I tools/e2e.py             # end-to-end tests of the built binary (python on Windows)
```

The result is `zig-out/bin/ggccstatus-<target>[.exe]`. The example image at the top of this page is made from the built binary's own output by `python3 -I tools/readme-image.py` (python on Windows); CI fails if it is stale (`--check`). Keep the image's alt text above in step by hand. To install a Linux build: `install -D -m 755 zig-out/bin/ggccstatus-x86_64-linux ~/.local/bin/ggccstatus` (or `-aarch64-linux`).

On Linux there is more:

```sh
GGCC_E2E_SUDO=1 python3 -I tools/e2e.py      # also the repositories owned by another user (needs passwordless sudo)
bash tools/build.sh aarch64-linux && GGCC_E2E_RUNNER=qemu-aarch64-static \
  python3 -I tools/e2e.py --target aarch64-linux   # the aarch64 binary under qemu-user
bash tools/linux-gates.sh zig-out/bin/ggccstatus-x86_64-linux gates-out   # system-call gates (needs strace)
bash tools/bench-linux.sh                    # benchmark this machine and apply the CI thresholds
```

`tools/bench-linux.sh` builds the binary and the do-nothing baseline, times both 1000 times through `/bin/sh` and directly, reads their CPU time and peak memory, checks the thresholds CI uses and runs the gates. Peak memory was exact to the page on the kernel measured (Linux 7.0); the script checks that first on yours, with a calibration program, and stops if it does not pass. It writes its results under `bench/results/raw/`. `BENCH_CPU=N` pins the runs to one CPU; `RUNS` and `COLD_RUNS` change the counts. Peak memory is read by stopping each run under ptrace at its exit, which Linux allows for a program's own child unless ptrace has been locked down (`kernel.yama.ptrace_scope` 2 or 3). Measure on an idle machine: the comparison with the baseline stays fair under load, but the absolute times do not.

## Going back

Put back the copy of `settings.json` made when installing, or change `statusLine.command` back to what it was, or delete the `statusLine` block. ggccstatus leaves nothing else behind: no files, no caches, no registry entries. Whatever your previous status line stored is left as it was; its own documentation says what can be deleted.

## Changes

- **1.1.0** (2026-12-07): the pace marker is shown on both windows whenever the reset time is plausible and the line has room, signed and with a unit: `▲+14%` ahead of an even burn (dim below 5, yellow from 5, red from 20), `▼-15%` behind it (green). In 1.0.x it was `▲14`, shown only from 5 points ahead. The marker is wider, so on a narrow terminal other segments are dropped a little sooner. It also contains the 1.0.1 changes below.
- **1.0.1** (not released on its own; part of 1.1.0): two Linux fixes; Windows behaves as in 1.0.0, and no flag or output changed.
  - When Claude Code, or whatever runs the program, passes a non-blocking stdin, the program now waits for the input instead of treating the empty first read as the end, which in 1.0.0 showed `!json`.
  - The git reader refuses a short read of `.git` or `HEAD` that claims to be larger than what was read (which a network or FUSE file system could produce; no local one does): no branch is shown instead of a cut one.

  Also new: Linux is now measured on a desktop as well as on CI runners, including peak memory, and CI traces fourteen situations instead of one; the aarch64 Linux binary is run through the end-to-end tests under emulation.
- **1.0.0** (2026-12-04): first release.

## License

MIT, see [LICENSE](LICENSE).
