# ggccstatus

A status line for [Claude Code](https://code.claude.com/docs/en/statusline) that costs as close to nothing as a separate process can.

```
ctx ▍░░░░░░░ 5%  5h █████▌░░ 68% 1h38m  7d █▎░░░░░░ 15% 6d0h  Fable 5.2 medium  ~\source\ggccstatus  main +321 -50  54m  v2.1.336
```

It shows how full the context window is, how much of the 5-hour and weekly limits is used and when each resets, a pace marker (`▲14`) when usage is running ahead of an even burn, the model and effort level, the working directory, the git branch, lines changed, session time and the Claude Code version.

## What it does not do

- No network access and no credentials. Usage comes only from the JSON Claude Code passes on stdin.
- No subprocesses. The git branch is read from `.git/HEAD` directly.
- No config file, no cache, no state. It writes nothing but its one line.

On Linux, CI traces a run and fails the build if the program makes any system call outside a short allowlist. On Windows the binary imports `kernel32.dll` and nothing else.

## Speed

Measured on Windows 11 through Git Bash, the way Claude Code runs it, 1000 interleaved runs:

| | Median per render | CPU | Peak memory | Size |
|---|---|---|---|---|
| An executable that does nothing | 32.5 ms | 8.0 M cycles | 3.3 MB | 3 KB |
| ggccstatus | 32.7 ms | 8.2 M cycles | 3.5 MB | 118 KB |

About 28 ms of that is Git Bash starting (the difference between running through it and running directly), which no status line program can avoid. Run directly, ggccstatus takes about 5 ms on Windows and about 0.2 ms on Linux. The full numbers and method are in `PLAN.md` sections 2.5 to 2.8.

## Install

1. Download the binary for your platform from the release page, or build it yourself (below). The release files are `ggccstatus-x86_64-windows.exe`, `ggccstatus-aarch64-windows.exe`, `ggccstatus-x86_64-linux`, `ggccstatus-aarch64-linux` and `SHA256SUMS`. To check a download: `sha256sum -c --ignore-missing SHA256SUMS`. The checksum file comes from the same page as the binaries, so it detects a damaged download, not a tampered release.
2. Copy it to a path without spaces under a short name, for example `~/.local/bin/ggccstatus` or `C:/Users/you/.local/bin/ggccstatus.exe`. On Linux, make it executable: `chmod +x ~/.local/bin/ggccstatus`.
3. Add this to `~/.claude/settings.json`:

```json
"statusLine": {
  "type": "command",
  "command": "C:/Users/you/.local/bin/ggccstatus.exe",
  "padding": 0,
  "refreshInterval": 60
}
```

On Windows use forward slashes: Claude Code runs the command through Git Bash, which eats backslashes. On Linux the command is just the path, for example `~/.local/bin/ggccstatus`.

`refreshInterval` keeps the reset countdowns moving while a session is idle; 60 seconds is enough because they are shown to the minute.

Windows may warn about an unsigned download the first time. The binaries are not code-signed; building from source avoids the question. The x86_64 binaries are tested on every change; the aarch64 ones are built and checked but have not been run on aarch64 hardware.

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

Flag values use only letters, digits and `_ . + -`, so the same command works through Git Bash and PowerShell. `NO_COLOR` is honoured.

## Reading the line

- `ctx` is how close the conversation is to auto-compaction. `–` means Claude Code has not reported it yet (the first second of a session).
- `5h` and `7d` are the subscription limits. They are missing for the first second of a session, after a window resets until the next reply, and always for API-key accounts, because Claude Code does not send them then.
- `▲14` means usage is 14 points ahead of an even burn through the window. It is yellow from 5 and red from 20.
- Percentages are green below 50, yellow from 50 and red from 80.
- On a narrow terminal, segments are dropped in a fixed order; the three percentages are always kept.
- `!json` means stdin was not usable JSON, `!flag` an unknown or invalid flag, `!panic` an internal error. The program always exits 0 so that the line is never blanked.

## Git branch

The branch is found by reading `.git` and `HEAD`, never by running git. To keep that safe in an untrusted checkout, the reader refuses network and device paths, a `HEAD` larger than 512 bytes or a `.git` file larger than a kilobyte, repositories owned by another user (Linux), and symlinks or junctions in place of `.git` or `HEAD` (Windows).

It is not a sandbox. A symlink in the middle of a path is still followed by the operating system, on Linux a symlinked `.git` or `HEAD` that points at one of your own files is followed, and a working directory on a network mount whose server has gone away can stall the lookup. The details are in `PLAN.md` section 6.5. `--no-git` turns the lookup off entirely.

## Build from source

Needs bash, curl, sha256sum and unzip (Windows, under Git Bash) or tar with xz (Linux). The script downloads Zig 0.17.1 into `.toolchain/` and verifies its SHA-256 before use.

```sh
bash tools/build.sh                 # the host
bash tools/build.sh x86_64-linux    # or: aarch64-linux x86_64-windows aarch64-windows
bash tools/test.sh                  # unit, golden and mutation tests
python3 -I tools/e2e.py             # end-to-end tests of the built binary (python on Windows)
```

The result is `zig-out/bin/ggccstatus-<target>[.exe]`.

## Coming from previous

ggccstatus shows the same core information from the same stdin fields, without the network fallback, the plan tier, the GitHub user or the changed-file counts. It does not read or migrate previous's settings.

After switching, these previous files (names as of v0.17.0) are no longer used and can be deleted if you do not plan to go back. ggccstatus never touches them:

- in the Claude directory (`~/.claude`): `.statusline-cache.json`, `.gh-users-cache.json`, `.dark-mode-cache.json` and the `.git-status-cache` folder. Leftover `.tmp-*` files there are also previous's; delete those only while no Claude Code session is running, and treat them as sensitive, because one of them can hold a copy of your login token;
- its configuration: `~/.config/previous/config.toml` (and the older `~/.config/previous.json`);
- the binary itself.

## Going back

Change `statusLine.command` back to what it was, or delete the `statusLine` block. ggccstatus leaves nothing else behind: no files, no caches, no registry entries.
