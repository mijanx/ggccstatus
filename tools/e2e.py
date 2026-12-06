"""End-to-end tests of the built binaries (run tools/build.sh first).

  python -I tools/e2e.py [--target x86_64-windows]

A Linux target other than the host's runs under an emulator named by GGCC_E2E_RUNNER, for example
  GGCC_E2E_RUNNER=qemu-aarch64-static python3 -I tools/e2e.py --target aarch64-linux
which needs that target's test-hooks binary (tools/build.sh aarch64-linux builds it).

Runs the release binary and the test-hooks binary as real processes: stdin handling, the flag
set, environment, the git branch reader on real directory trees, the panic path, the shell
wrappers Claude Code can use, and byte-exact golden output with a fixed clock.
"""
import json
import os
import platform
import shlex
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IS_WIN = os.name == "nt"


def host_target():
    arch = {"amd64": "x86_64", "x86_64": "x86_64", "arm64": "aarch64", "aarch64": "aarch64"}[platform.machine().lower()]
    return f"{arch}-{'windows' if IS_WIN else 'linux'}"


TARGET = sys.argv[sys.argv.index("--target") + 1] if "--target" in sys.argv else host_target()
EXT = ".exe" if TARGET.endswith("windows") else ""
RELEASE = os.path.join(ROOT, "zig-out", "bin", f"ggccstatus-{TARGET}{EXT}")
HOOKS = os.path.join(ROOT, "zig-out", "bin", f"ggccstatus-testhooks{EXT}" if TARGET == host_target() else f"ggccstatus-testhooks-{TARGET}{EXT}")
# The emulator a foreign target runs under (a command and its arguments), or nothing.
RUNNER = os.environ.get("GGCC_E2E_RUNNER", "").split() if TARGET != host_target() else []
if TARGET != host_target() and (IS_WIN or not RUNNER):
    sys.exit(f"{TARGET} is not this host's target; on Linux set GGCC_E2E_RUNNER (for example qemu-aarch64-static)")


def argv(exe, *args):
    """The command line that runs one of our binaries, under the emulator if there is one."""
    return [*RUNNER, exe, *args]


def shell_word(exe):
    """The same, as text for a shell command line."""
    return " ".join(shlex.quote(a) for a in argv(exe))
T0 = "1796341000"  # the clock used by tests/cases.zig

failures = []
count = 0


def base_env(**extra):
    """A minimal, fully controlled environment."""
    env = {}
    for keep in ("SystemRoot", "SYSTEMROOT", "PATH", "TEMP", "TMP"):
        if keep in os.environ:
            env[keep] = os.environ[keep]
    env.update({"COLUMNS": "200", "NO_COLOR": "1"})
    env.update({k: v for k, v in extra.items() if v is not None})
    for k, v in extra.items():
        if v is None:
            env.pop(k, None)
    return env


def run(exe, stdin=b"", args=(), env=None, cwd=None):
    p = subprocess.run(argv(exe, *args), input=stdin, capture_output=True, env=env or base_env(), cwd=cwd, timeout=30)
    return p.returncode, p.stdout, p.stderr


def check(name, cond, detail=""):
    global count
    count += 1
    if not cond:
        failures.append(f"{name}: {detail}")
        print(f"FAIL {name} {detail}")


def one_line(out):
    return out.endswith(b"\n") and out.count(b"\n") == 1 and len(out) > 1


def payload(**fields):
    return json.dumps(fields).encode("utf-8")


def fixture(name):
    return open(os.path.join(ROOT, "fixtures", name), "rb").read()


def golden(name):
    return open(os.path.join(ROOT, "tests", "golden", name + ".txt"), "rb").read()


def test_fixtures():
    for f in sorted(os.listdir(os.path.join(ROOT, "fixtures"))):
        if not f.endswith(".json"):
            continue
        for exe in (RELEASE, HOOKS):
            code, out, err = run(exe, fixture(f))
            check(f"fixture {f}", code == 0 and one_line(out) and err == b"", repr((code, out[:80], err[:80])))
            check(f"fixture {f} shows the model", b"Fable 5.2" in out, repr(out[:120]))


def test_bad_input():
    cases = {
        "empty": b"",
        "garbage": b"\x00\xff\x1b[31m not json",
        "array": b"[1,2,3]",
        "truncated": fixture("01-plain-rl-ctx-prompted-cache.json")[:700],
        "1 MiB of zeros": b"\x00" * (1 << 20),
        "8 MiB of braces": b"{" * (8 << 20),
        "oversized valid document": b'{"pad":"' + b"x" * 100_000 + b'","model":{"display_name":"Late"}}',
    }
    for name, data in cases.items():
        code, out, err = run(RELEASE, data)
        check(f"bad input: {name}", code == 0 and one_line(out) and err == b"", repr((code, out[:80], err[:80])))
        check(f"bad input: {name} is flagged", b"!json" in out, repr(out[:120]))
        check(f"bad input: {name} has no control bytes", all(b >= 0x20 for b in out[:-1]), repr(out[:120]))
        if name == "empty":
            check("empty stdin gives the fallback line", out == b"ggccstatus !json\n", repr(out))
        if name == "oversized valid document":
            # The document is cut at 64 KiB, so its late field must not appear.
            check("input beyond the buffer is discarded", b"Late" not in out, repr(out))


def test_arguments():
    """Arguments and environment variables reach the program on both platforms."""
    data = fixture("01-plain-rl-ctx-prompted-cache.json")
    code, out, _ = run(RELEASE, data, ["--segments=ctx+model", "--bar=0"])
    check("arguments are applied", out == b"ctx 12%  Fable 5.2\n", repr(out))
    code, out, _ = run(RELEASE, data, ["--bogus"])
    check("unknown flag shows !flag and still renders", code == 0 and b"!flag" in out and b"Fable 5.2" in out, repr(out))
    code, out, _ = run(RELEASE, data, ["x" * 5000])
    check("an enormous argument is rejected, not a crash", code == 0 and b"!flag" in out, repr(out[-40:]))
    code, out, _ = run(RELEASE, data, ['--segments=ctx+"model"', "--bar=0"])
    check("quoted argument text is not a valid value", code == 0 and b"!flag" in out, repr(out[-40:]))
    code, out, _ = run(RELEASE, data, env=base_env(COLUMNS="50"))
    check("COLUMNS=50 keeps the three percentages", out.count(b"%") == 3 and len(out.decode()) - 1 <= 46, repr(out))
    code, out, _ = run(RELEASE, data, env=base_env(COLUMNS="banana"))
    check("unparseable COLUMNS falls back to 80", code == 0 and len(out.decode()) - 1 <= 76, repr(out))
    env = base_env(NO_COLOR=None)
    code, out, _ = run(RELEASE, data, env=env)
    check("colour unless NO_COLOR is set", b"\x1b[0m" in out, repr(out[:60]))
    code, out, _ = run(RELEASE, data)
    check("NO_COLOR switches colour off", b"\x1b" not in out, repr(out[:60]))
    code, out, _ = run(RELEASE, data, env=base_env(CLAUDE_CONFIG_DIR=os.path.join(os.sep, "x", ".claude-work")))
    check("profile from CLAUDE_CONFIG_DIR", b"[work]" in out, repr(out))


def test_shell_wrapper():
    """Through a shell, as Claude Code runs the command: Git Bash on Windows (the form captured in
    PLAN.md 2.4) and PowerShell (its fallback when Git Bash is absent), /bin/sh on Linux."""
    data = fixture("01-plain-rl-ctx-prompted-cache.json")
    if IS_WIN:
        shell = os.environ.get("GGCC_BASH", r"C:\Program Files\Git\bin\bash.exe")
        if not os.path.exists(shell):
            check("Git Bash is available for the shell-wrapper test", False, f"not found: {shell} (set GGCC_BASH)")
            return
    else:
        shell = "/bin/sh"
    # The test-hooks build with a fixed clock, so a minute boundary cannot fall between two runs.
    exe = HOOKS.replace("\\", "/")
    direct = run(HOOKS, data, ["--lines=2", "--segments=ctx+5h+7d+model", "--bar=12"], env=base_env(GGCC_TEST_NOW=T0))
    check("the direct run for the wrapper comparison is sane", direct[0] == 0 and direct[1].count(b"\n") == 2 and b"3h53m" in direct[1], repr(direct[1]))
    # Quoted, so that a checkout whose path has a space in it does not break the test.
    command = f"{exe if IS_WIN else shell_word(exe)} --lines=2 --segments=ctx+5h+7d+model --bar=12"
    p = subprocess.run([shell, "-c", command], input=data, capture_output=True, env=base_env(GGCC_TEST_NOW=T0), timeout=30)
    check("shell wrapper gives the same output as a direct run", p.returncode == 0 and p.stdout == direct[1] and b"!flag" not in p.stdout,
          repr((p.stdout, direct[1])))
    if not IS_WIN:
        # Which shell Claude Code uses on Linux has not been captured (PLAN.md 9): /bin/sh is dash
        # on Debian and Ubuntu and bash elsewhere, and a user's own shell may be either.
        bash = shutil.which("bash")
        check("bash is available for the second wrapper test", bash is not None)
        if bash:
            p = subprocess.run([bash, "-c", command], input=data, capture_output=True, env=base_env(GGCC_TEST_NOW=T0), timeout=30)
            check("bash -c gives the same output as a direct run", p.returncode == 0 and p.stdout == direct[1], repr(p.stdout))
    if IS_WIN:
        ps = shutil.which("powershell")
        check("PowerShell is available for the pass-through test", ps is not None)
        if ps:
            # PowerShell does not start reliably from a stripped environment, so this one test
            # inherits the caller's and overrides only what the comparison depends on.
            ps_env = dict(os.environ, COLUMNS="200", NO_COLOR="1", GGCC_TEST_NOW=T0)
            for name in ("GIT_DIR", "GIT_CEILING_DIRECTORIES", "CLAUDE_CONFIG_DIR"):
                ps_env.pop(name, None)
            p = subprocess.run([ps, "-NoProfile", "-Command", f"& '{exe}' --lines=2 --segments=ctx+5h+7d+model --bar=12"],
                               input=data, capture_output=True, env=ps_env, timeout=120)
            check("PowerShell passes the flags through unchanged",
                  p.returncode == 0 and p.stdout.replace(b"\r\n", b"\n") == direct[1] and b"!flag" not in p.stdout,
                  repr((p.stdout, direct[1])))


def test_flag_set():
    """Every flag in PLAN.md 6.7, through a real command line."""
    data = fixture("01-plain-rl-ctx-prompted-cache.json")
    code, out, _ = run(RELEASE, args=["--version"])
    check("--version", code == 0 and out.startswith(b"ggccstatus ") and one_line(out), repr(out))
    code, out, _ = run(RELEASE, args=["--help"])
    check("--help", code == 0 and b"--segments" in out and b"statusLine" in out, repr(out[:80]))
    code, out, _ = run(RELEASE, data, ["--lines=2"])
    check("--lines=2 prints two lines", code == 0 and out.count(b"\n") == 2 and b"!flag" not in out, repr(out))
    code, out, _ = run(RELEASE, data, ["--lines=1"])
    check("--lines=1 prints one line", code == 0 and out.count(b"\n") == 1 and b"!flag" not in out, repr(out))
    code, out, _ = run(RELEASE, data, ["--lines=9", "--color=mauve"])
    check("invalid values show !flag and keep the defaults", code == 0 and b"!flag" in out and out.count(b"\n") == 1, repr(out))
    code, out, _ = run(RELEASE, data, ["--ascii"])
    check("--ascii draws with ASCII", code == 0 and all(b < 0x80 for b in out) and b"#" in out and b"!flag" not in out, repr(out))
    # Context is 12% in this fixture: 4 cells give half a cell, 16 cells give two full cells less an eighth.
    code, out, _ = run(RELEASE, data, ["--bar=4", "--segments=ctx"])
    check("--bar=4", out.decode() == "ctx \u258c\u2591\u2591\u2591 12%\n", repr(out))
    code, out, _ = run(RELEASE, data, ["--bar=16", "--segments=ctx"])
    check("--bar=16", out.decode() == "ctx \u2588\u2589" + "\u2591" * 14 + " 12%\n", repr(out))
    code, out, _ = run(RELEASE, data, ["--bar=0", "--segments=ctx"])
    check("--bar=0", out == b"ctx 12%\n", repr(out))
    for seg, expected in (("ctx", "ctx \u2588\u2591\u2591\u2591\u2591\u2591\u2591\u2591 12%"),
                          ("5h", None), ("7d", None), ("model", "Fable 5.2"), ("effort+model", "Fable 5.2 medium"),
                          ("cwd", None), ("lines", "+321 -50"), ("elapsed", "54m"), ("version", "v2.1.336")):
        code, out, _ = run(RELEASE, data, [f"--segments={seg}"])
        text = out.decode().rstrip("\n")
        ok = code == 0 and one_line(out) and "!flag" not in text and (expected is None or text == expected)
        check(f"--segments={seg}", ok, repr(text))
    for bad in ("--segments=ctx+nope", "--segments=", "--segments=ctx,model", "--bar=3", "--padding=9", "--lines=0"):
        code, out, _ = run(RELEASE, data, [bad])
        check(f"{bad} shows !flag and renders with the default", code == 0 and one_line(out) and b"!flag" in out and b"Fable 5.2" in out, repr(out[-60:]))
    code, out, _ = run(RELEASE, data, ["--segments=5h+7d"])
    check("--segments=5h+7d shows both windows and nothing else",
          out.decode().startswith("5h ") and "  7d " in out.decode() and "ctx" not in out.decode() and "Fable" not in out.decode(), repr(out))
    code, out, _ = run(RELEASE, data, ["--segments=profile+model"], env=base_env(CLAUDE_CONFIG_DIR=os.path.join(os.sep, "x", ".claude-work")))
    check("--segments=profile+model", out == b"Fable 5.2  [work]\n", repr(out))
    code, out, _ = run(RELEASE, data, ["--padding=0"], env=base_env(COLUMNS="60"))
    wide = len(out.decode()) - 1
    check("--padding=0 leaves the default width", code == 0 and 60 - 4 - 16 < wide <= 60 - 4, repr(out))
    code, out, _ = run(RELEASE, data, ["--padding=8"], env=base_env(COLUMNS="60"))
    check("--padding narrows the line", code == 0 and len(out.decode()) - 1 <= 60 - 4 - 16, repr(out))
    code, out, _ = run(RELEASE, data, ["--ascii"] * 32)
    check("32 flags are accepted", code == 0 and b"!flag" not in out, repr(out[-40:]))
    code, out, _ = run(RELEASE, data, ["--ascii"] * 33)
    check("a 33rd flag shows !flag", code == 0 and b"!flag" in out, repr(out[-40:]))
    env = base_env(NO_COLOR=None)
    for mode, marker in (("16", b"\x1b[32m"), ("256", b"\x1b[38;5;"), ("true", b"\x1b[38;2;"), ("auto", b"\x1b[32m")):
        code, out, _ = run(RELEASE, data, [f"--color={mode}"], env=env)
        check(f"--color={mode}", code == 0 and marker in out and b"!flag" not in out, repr(out[:60]))
    code, out, _ = run(RELEASE, data, ["--color=none"], env=env)
    check("--color=none", b"\x1b" not in out and b"!flag" not in out, repr(out[:60]))
    code, out, _ = run(RELEASE, data, ["--color=true"])
    check("NO_COLOR wins over --color", b"\x1b" not in out, repr(out[:60]))
    # A flag that a POSIX-emulating shell has rewritten into a path is just an unknown argument.
    code, out, _ = run(RELEASE, data, ["C:/Program Files/Git/lines=2"])
    check("a path-mangled flag shows !flag", code == 0 and b"!flag" in out and out.count(b"\n") == 1, repr(out[-40:]))


def test_hooks_build():
    data = fixture("01-plain-rl-ctx-prompted-cache.json")
    code, out, err = run(HOOKS, data, env=base_env(GGCC_TEST_PANIC="1"))
    check("a failed safety check prints the panic line and exits 0",
          code == 0 and out == b"ggccstatus !panic\n" and err == b"", repr((code, out, err)))
    check("golden match end to end: state-internal-panic", out == golden("state-internal-panic"), repr((out, golden("state-internal-panic"))))
    code, out, _ = run(RELEASE, data, env=base_env(GGCC_TEST_PANIC="1", GGCC_TEST_NOW="1"))
    check("the release build ignores the test hooks", code == 0 and b"!panic" not in out and b"Fable 5.2" in out, repr(out))
    release_bytes = open(RELEASE, "rb").read()
    check("the release binary does not contain the hook names", b"GGCC_TEST" not in release_bytes
          and "GGCC_TEST".encode("utf-16-le") not in release_bytes)

    # Byte-exact golden output through the whole program, with the clock fixed. The cases whose
    # environment can be reproduced from outside: no branch, and paths that suit the host.
    if IS_WIN:
        env = base_env(GGCC_TEST_NOW=T0, USERPROFILE=r"C:\Users\user", GIT_CEILING_DIRECTORIES="C:\\")
        for fx, name in (("01-plain-rl-ctx-prompted-cache.json", "state-not-in-git-repo"),
                         ("03-plain-no-rl-ctx-null.json", "state-session-start-not-in-git-repo")):
            # --no-git: these cases have no branch, whatever happens to exist at that path here.
            code, out, _ = run(HOOKS, fixture(fx), ["--no-git"], env=env)
            check(f"golden match end to end: {name}", out == golden(name), repr((out, golden(name))))
    for name, stdin, args, env in (
        ("state-malformed-empty", b"", [], {}),
        ("state-malformed-not-json", b"<html>502 Bad Gateway</html>", [], {}),
        ("state-bad-flag-and-malformed", b"", ["--nope"], {}),
        ("state-malformed-empty-width-14", b"", [], {"COLUMNS": "14"}),
        ("state-bad-flag-and-malformed-width-14", b"", ["--nope"], {"COLUMNS": "14"}),
    ):
        code, out, _ = run(HOOKS, stdin, args, env=base_env(GGCC_TEST_NOW=T0, **env))
        check(f"golden match end to end: {name}", out == golden(name), repr((out, golden(name))))
    one_window = (b'{"model":{"display_name":"Opus"},"context_window":{"used_percentage":20},'
                  b'"rate_limits":{"seven_day":{"used_percentage":33,"resets_at":1796868000}}}')
    code, out, _ = run(HOOKS, one_window, env=base_env(GGCC_TEST_NOW=T0))
    check("golden match end to end: state-one-window-missing", out == golden("state-one-window-missing"), repr(out))
    code, out, _ = run(HOOKS, one_window, env=base_env(GGCC_TEST_NOW="1796868001"))
    check("the fixed clock drives the countdown: past the reset there is none", b"6d2h" not in out and b"33%" in out, repr(out))


# The inputs of tests/cases.zig that the Linux golden cases render (Zig joins multi-line string
# literals with a newline). If a copy here drifted from the original, the byte comparison fails.
BUSY = "\n".join((
    '{"cwd":"/home/user/src/app","version":"2.1.336","model":{"id":"claude-fable-5-2","display_name":"Fable 5.2"},',
    '"effort":{"level":"high"},"cost":{"total_lines_added":1204,"total_lines_removed":377,"total_duration_ms":7260000},',
    '"context_window":{"used_percentage":83},',
    '"rate_limits":{"five_hour":{"used_percentage":91,"resets_at":1796350000},"seven_day":{"used_percentage":64,"resets_at":1796700000}}}',
)).encode()
CALM = "\n".join((
    '{"cwd":"/home/user/src/app","version":"2.1.336","model":{"display_name":"Fable 5.2"},',
    '"context_window":{"used_percentage":31},',
    '"rate_limits":{"five_hour":{"used_percentage":26,"resets_at":1796355400},"seven_day":{"used_percentage":12,"resets_at":1796868000}}}',
)).encode()


def thresholds(ctx, week, five_in, week_in):
    t0 = int(T0)
    return (f'{{"context_window":{{"used_percentage":{ctx}}},"rate_limits":{{"five_hour":{{"used_percentage":{ctx + 19},'
            f'"resets_at":{t0 + five_in}}},"seven_day":{{"used_percentage":{week},"resets_at":{t0 + week_in}}}}}}}').encode()


def test_linux_golden():
    """Byte-exact golden output of the Linux cases through the whole program: the Linux
    environment of tests/cases.zig (HOME=/home/user, 200 columns, branch main) is reproduced from
    outside the process, with the branch read from a real git directory named by GIT_DIR."""
    if IS_WIN:
        return
    tmp = os.path.realpath(tempfile.mkdtemp(prefix="ggcc-golden-"))
    try:
        def git_dir(branch):
            d = os.path.join(tmp, f"repo-{len(os.listdir(tmp))}", ".git")
            write(os.path.join(d, "HEAD"), f"ref: refs/heads/{branch}\n")
            return d
        main = git_dir("main")
        long_branch = git_dir("team/release-42/1234_ExampleLongBranchName-with-an-even-longer-tail")
        long_branch_110 = git_dir("team/release-42/1234_ExampleLongBranchName")
        colour = {"NO_COLOR": None}
        cases = [
            ("busy-linux", BUSY, [], {}),
            ("busy-linux-color16", BUSY, [], colour),
            ("busy-linux-color256", BUSY, ["--color=256"], colour),
            ("busy-linux-truecolor", BUSY, ["--color=true"], colour),
            ("busy-linux-color-flag-none", BUSY, ["--color=none"], colour),
            ("calm-linux-color16", CALM, [], colour),
            ("thresholds-below", thresholds(49, 79, 6480, 241920), [], colour),
            ("thresholds-at", thresholds(50, 80, 6480, 241920), [], colour),
            ("reset-just-beyond-window", thresholds(10, 10, 18030, 604860), [], {}),
            ("reset-too-far-beyond-window", thresholds(10, 10, 18061, 604861), [], {}),
            ("width-76-padding-2", BUSY, ["--padding=2"], {"COLUMNS": "76"}),
            ("two-lines", BUSY, ["--lines=2"], {}),
            ("two-lines-width-60", BUSY, ["--lines=2"], {"COLUMNS": "60"}),
            ("ascii", BUSY, ["--ascii"], {}),
            ("bar-16", BUSY, ["--bar=16"], {}),
            ("bar-0", BUSY, ["--bar=0"], {}),
            ("segments-usage-only", BUSY, ["--segments=ctx+5h+7d"], {}),
            ("long-branch", BUSY, [], {"GIT_DIR": long_branch}),
            ("long-branch-width-110", BUSY, [], {"GIT_DIR": long_branch_110, "COLUMNS": "110"}),
        ]
        for cols in (120, 100, 80, 76, 70, 60, 50, 42, 41, 40, 30, 27, 26, 24, 15, 14):
            cases.append((f"width-{cols}", BUSY, [], {"COLUMNS": str(cols)}))
        cases.append(("width-unset", BUSY, [], {"COLUMNS": None}))
        for name, stdin, args, extra in cases:
            env = {"GGCC_TEST_NOW": T0, "HOME": "/home/user", "GIT_DIR": main, "GIT_CEILING_DIRECTORIES": None,
                   "CLAUDE_CONFIG_DIR": None}
            env.update(extra)
            code, out, err = run(HOOKS, stdin, args, env=base_env(**env))
            check(f"golden match end to end (Linux): {name}", code == 0 and err == b"" and out == golden(name),
                  repr((out, golden(name))))
    finally:
        shutil.rmtree(tmp, ignore_errors=True)


def test_stdin_delivery():
    """PLAN.md rule 5: stdin is read to the end, however it arrives. Claude Code's pipe may hand
    the document over in pieces, and on Linux a Node parent may give the child a socket instead of
    a pipe; the line must be the same as when the whole document is written at once."""
    data = fixture("01-plain-rl-ctx-prompted-cache.json")
    want = run(HOOKS, data, env=base_env(GGCC_TEST_NOW=T0))[1]
    check("the single-write reference run is sane", want.count(b"\n") == 1 and b"Fable 5.2" in want, repr(want))
    pieces = [data[:5], data[5:700], data[700:]]

    def feed(write_end, close):
        try:
            time.sleep(0.03)  # the program starts reading before anything has been written
            for piece in pieces:
                write_end(piece)
                time.sleep(0.03)
            close()
        except BrokenPipeError:
            pass  # the program stopped reading early; the output comparison reports it

    p = subprocess.Popen(argv(HOOKS), stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=base_env(GGCC_TEST_NOW=T0))
    # communicate() closes stdin itself; closing it first makes Python 3.12 fail on its flush.
    feed(lambda b: (p.stdin.write(b), p.stdin.flush()), lambda: None)
    out, err = p.communicate(timeout=30)
    check("stdin written in three pieces with pauses gives the same line", p.returncode == 0 and out == want and err == b"", repr(out))
    if not IS_WIN:
        parent, child = socket.socketpair()
        p = subprocess.Popen(argv(HOOKS), stdin=child, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=base_env(GGCC_TEST_NOW=T0))
        child.close()
        feed(parent.sendall, lambda: parent.shutdown(socket.SHUT_WR))
        out, err = p.communicate(timeout=30)
        parent.close()
        check("stdin from a socket, in pieces, gives the same line", p.returncode == 0 and out == want and err == b"", repr(out))
        # A non-blocking stdin (the flag belongs to the open file, so a parent can pass one on):
        # a read before the data arrives fails with EAGAIN, which is not the end of input.
        parent, child = socket.socketpair()
        child.setblocking(False)
        p = subprocess.Popen(argv(HOOKS), stdin=child, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=base_env(GGCC_TEST_NOW=T0))
        child.close()
        # Write only once the program is waiting in ppoll (system call 271 on x86_64, 73 on
        # aarch64; under an emulator it is the emulator's own wait), so that the EAGAIN path is
        # taken on every run rather than when the timing happens to allow it.
        ppoll_nr = {"x86_64": "271", "aarch64": "73"}.get(host_target().split("-")[0])
        waited, readable = False, True
        deadline = time.monotonic() + 20
        while ppoll_nr and time.monotonic() < deadline and p.poll() is None:
            try:
                waited = open(f"/proc/{p.pid}/syscall").read().split(" ", 1)[0] == ppoll_nr
            except OSError:
                readable = False  # ptrace_scope 2 or 3, or hidepid: the kernel will not say
                break
            if waited:
                break
            time.sleep(0.005)
        if readable:
            check("the program was seen waiting for input before any was written", waited)
        else:
            print("note: /proc/<pid>/syscall cannot be read here, so the test could not confirm that the program "
                  "was waiting before the input arrived (tools/linux-gates.py checks the same path with strace)")
            time.sleep(0.2)
        feed(parent.sendall, lambda: parent.shutdown(socket.SHUT_WR))
        out, err = p.communicate(timeout=30)
        parent.close()
        check("a non-blocking stdin is waited on, not taken as empty", p.returncode == 0 and out == want and err == b"", repr(out))
        # A closed stdin is end of input, not a hang or a crash. Not under an emulator: it opens
        # files of its own as it starts, and one of them can land on the free descriptor 0.
        if not RUNNER:
            p = subprocess.run(["/bin/sh", "-c", f"exec {shell_word(RELEASE)} <&-"], capture_output=True, env=base_env(), timeout=30)
            check("a closed stdin gives the fallback line", p.returncode == 0 and p.stdout == b"ggccstatus !json\n", repr(p.stdout))


def run_with_stdin(stdin):
    """Run the release binary with a given stdin; a hang is reported as a failed check, not a traceback."""
    try:
        return subprocess.run(argv(RELEASE), stdin=stdin, capture_output=True, env=base_env(), timeout=30)
    except subprocess.TimeoutExpired:
        return None


def test_console():
    """With stdin attached to a terminal the program prints help and returns at once."""
    if IS_WIN:
        # CONIN$ is this process's console, if it has one. A CI job has none; then skip visibly.
        try:
            conin = open("CONIN$", "rb")
        except OSError:
            conin = None
            print("note: no console available, console detection not exercised on this run")
        if conin is not None:
            with conin:
                p = run_with_stdin(conin)
            check("stdin on a console prints help instead of waiting",
                  p is not None and p.returncode == 0 and b"--segments" in p.stdout, "timed out" if p is None else repr(p.stdout[:80]))
    else:
        import pty
        master, slave = pty.openpty()
        try:
            p = run_with_stdin(slave)
        finally:
            os.close(master)
            os.close(slave)
        check("stdin on a terminal prints help instead of waiting",
              p is not None and p.returncode == 0 and b"--segments" in p.stdout, "timed out" if p is None else repr(p.stdout[:80]))
    p = run_with_stdin(subprocess.DEVNULL)
    check("stdin from the null device is read as empty input, not as a console",
          p is not None and p.stdout == b"ggccstatus !json\n", "timed out" if p is None else repr(p.stdout[:80]))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


def branch_of(cwd, args=(), **env):
    code, out, err = run(RELEASE, payload(cwd=cwd, model={"display_name": "M"}), ["--segments=branch+model", *args], env=base_env(**env))
    check(f"git run in {os.path.basename(cwd)} exits cleanly", code == 0 and one_line(out), repr((code, out, err)))
    text = out.decode("utf-8").rstrip("\n")
    # Exactly the model alone, or the model and a branch: anything else is not "no branch".
    check(f"git run in {os.path.basename(cwd)} prints the model and at most a branch",
          text == "M" or (text.startswith("M  ") and "  " not in text[3:]), repr(text))
    return text[3:] if text.startswith("M  ") else ""


def test_git():
    tmp = os.path.realpath(tempfile.mkdtemp(prefix="ggcc-e2e-"))
    try:
        # Stop the upward search at the temp dir, whatever repositories exist above it.
        ceil = {"GIT_CEILING_DIRECTORIES": os.path.dirname(tmp), "GIT_DIR": None}
        plain = os.path.join(tmp, "plain")
        write(os.path.join(plain, ".git", "HEAD"), "ref: refs/heads/main\n")
        os.makedirs(os.path.join(plain, "src", "deep"))
        check("branch in repository root", branch_of(plain, **ceil) == "main")
        check("branch from a subdirectory", branch_of(os.path.join(plain, "src", "deep"), **ceil) == "main")
        check("--no-git", branch_of(plain, ["--no-git"], **ceil) == "")

        crlf = os.path.join(tmp, "crlf")
        os.makedirs(os.path.join(crlf, ".git"))
        with open(os.path.join(crlf, ".git", "HEAD"), "wb") as fh:
            fh.write(b"ref: refs/heads/feature/x\r\n")
        check("CRLF HEAD and slash in branch", branch_of(crlf, **ceil) == "feature/x")

        detached = os.path.join(tmp, "detached")
        write(os.path.join(detached, ".git", "HEAD"), "0123abcdef0123abcdef0123abcdef0123abcdef\n")
        check("detached HEAD shows a short hash", branch_of(detached, **ceil) == "0123abc")

        reftable = os.path.join(tmp, "reftable")
        write(os.path.join(reftable, ".git", "HEAD"), "ref: refs/heads/.invalid\n")
        check("reftable placeholder is not shown", branch_of(reftable, **ceil) == "")

        main_repo = os.path.join(tmp, "main-repo")
        write(os.path.join(main_repo, ".git", "HEAD"), "ref: refs/heads/main\n")
        write(os.path.join(main_repo, ".git", "worktrees", "wt", "HEAD"), "ref: refs/heads/topic\n")
        wt = os.path.join(tmp, "wt")
        gitdir = os.path.join(main_repo, ".git", "worktrees", "wt").replace("\\", "/")
        write(os.path.join(wt, ".git"), f"gitdir: {gitdir}\n")
        os.makedirs(os.path.join(wt, "sub"))
        check("linked worktree (.git file, absolute gitdir)", branch_of(os.path.join(wt, "sub"), **ceil) == "topic")
        code, out, _ = run(RELEASE, payload(cwd=wt, model={"display_name": "M"}), ["--segments=branch+model"], env=base_env(**ceil))
        check("golden match end to end: state-linked-worktree-branch-read",
              out == golden("state-linked-worktree-branch-read"), repr((out, golden("state-linked-worktree-branch-read"))))

        sub = os.path.join(main_repo, "sub")
        write(os.path.join(main_repo, ".git", "modules", "sub", "HEAD"), "ref: refs/heads/submodule-branch\n")
        write(os.path.join(sub, ".git"), "gitdir: ../.git/modules/sub\n")
        check("submodule (.git file, relative gitdir)", branch_of(sub, **ceil) == "submodule-branch")

        nowhere = os.path.join(tmp, "nowhere", "a", "b")
        os.makedirs(nowhere)
        check("no repository", branch_of(nowhere, **ceil) == "")
        check("ceiling stops the search", branch_of(os.path.join(plain, "src", "deep"),
                                                     GIT_CEILING_DIRECTORIES=os.path.join(plain, "src"), GIT_DIR=None) == "")
        check("GIT_DIR overrides discovery", branch_of(nowhere, GIT_DIR=os.path.join(detached, ".git"),
                                                      GIT_CEILING_DIRECTORIES=None) == "0123abc")
        check("stdin worktree.branch wins over the filesystem",
              run(RELEASE, payload(cwd=plain, worktree={"branch": "from-stdin"}), ["--segments=branch"],
                  env=base_env(**ceil))[1] == b"from-stdin\n")

        hostile = os.path.join(tmp, "hostile")
        os.makedirs(os.path.join(hostile, ".git"))
        with open(os.path.join(hostile, ".git", "HEAD"), "wb") as fh:
            fh.write(b"ref: refs/heads/\x1b[31mred\x07\xe2\x80\xaeevil")
        out = branch_of(hostile, **ceil)
        check("control characters in HEAD are stripped, the rest is shown", out == "[31mredevil", repr(out))

        oversized = os.path.join(tmp, "oversized")
        os.makedirs(os.path.join(oversized, ".git"))
        with open(os.path.join(oversized, ".git", "HEAD"), "wb") as fh:
            fh.write(b"ref: refs/heads/" + b"b" * 600 + b"\n")
        check("a HEAD larger than 512 bytes shows no branch", branch_of(oversized, **ceil) == "")
        big_gitfile = os.path.join(tmp, "big-gitfile")
        os.makedirs(big_gitfile)
        with open(os.path.join(big_gitfile, ".git"), "wb") as fh:
            fh.write(b"gitdir: " + os.path.join(detached, ".git").encode() + b" " * 1100 + b"x\n")
        check("a .git file larger than 1024 bytes shows no branch", branch_of(big_gitfile, **ceil) == "")

        sep = ";" if IS_WIN else ":"
        check("several ceiling entries", branch_of(os.path.join(plain, "src", "deep"), GIT_DIR=None,
                                                   GIT_CEILING_DIRECTORIES=sep.join([tmp, os.path.join(plain, "src"), nowhere])) == "")
        check("a ceiling list too long to read shows no branch",
              branch_of(plain, GIT_DIR=None, GIT_CEILING_DIRECTORIES=sep.join([os.path.join(tmp, "x" * 200)] * 8)) == "")
        check("a GIT_DIR too long to read shows no branch",
              branch_of(plain, GIT_DIR=os.path.join(tmp, *["d" * 200] * 6), GIT_CEILING_DIRECTORIES=None) == "")
        check("relative GIT_DIR is resolved against the working directory",
              branch_of(detached, GIT_DIR=".git", GIT_CEILING_DIRECTORIES=None) == "0123abc")
        home_var = "USERPROFILE" if IS_WIN else "HOME"
        long_home = os.path.join(os.sep, *["h" * 200] * 6)
        code, out, _ = run(RELEASE, payload(cwd=os.path.join(long_home[:900], "p"), model={"display_name": "M"}),
                           ["--segments=cwd+model"], env=base_env(**{home_var: long_home}))
        check("a home directory too long to read is treated as unset, not cut and matched",
              code == 0 and one_line(out) and b"~" not in out and b"M" in out, repr(out))
        colour_payload = payload(cwd=plain, model={"display_name": "M"})
        code, out, _ = run(RELEASE, colour_payload, env=base_env(NO_COLOR=None, **ceil))
        check("control: this payload is coloured by default", code == 0 and b"\x1b[" in out, repr(out[:60]))
        code, out, _ = run(RELEASE, colour_payload, env=base_env(NO_COLOR="x" * 100, **ceil))
        check("a long NO_COLOR value still switches colour off", code == 0 and b"\x1b" not in out, repr(out[:60]))
        code, out, _ = run(RELEASE, colour_payload, env=base_env(NO_COLOR="", **ceil))
        check("an empty NO_COLOR does not switch colour off (no-color.org)", code == 0 and b"\x1b[" in out, repr(out[:60]))

        if IS_WIN:
            junction = os.path.join(tmp, "junction")
            os.makedirs(junction)
            made = subprocess.run(["cmd", "/c", "mklink", "/J", os.path.join(junction, ".git"), os.path.join(plain, ".git")],
                                  capture_output=True)
            if made.returncode == 0:
                check("a .git that is a junction is not followed", branch_of(junction, **ceil) == "")
            else:
                check("junction could be created for the test", False, repr(made.stderr))
        else:
            linked = os.path.join(tmp, "linked")
            os.makedirs(os.path.join(linked, ".git"))
            os.symlink(os.path.join(plain, ".git", "HEAD"), os.path.join(linked, ".git", "HEAD"))
            check("a HEAD symlinked to an ordinary file of ours is read", branch_of(linked, **ceil) == "main")
            # A repository owned by someone else. Needs root to set up, so it only runs where
            # passwordless sudo is known to exist (CI sets GGCC_E2E_SUDO=1).
            if os.environ.get("GGCC_E2E_SUDO") == "1" and os.geteuid() != 0:
                foreign = os.path.join(tmp, "foreign")
                script = (f"mkdir -p '{foreign}/.git' && printf 'ref: refs/heads/theirs\\n' > '{foreign}/.git/HEAD' "
                          f"&& chmod -R a+rX '{foreign}'")
                made = subprocess.run(["sudo", "-n", "sh", "-c", script], capture_output=True)
                check("root-owned repository could be created for the test", made.returncode == 0, repr(made.stderr))
                if made.returncode == 0:
                    check("the root-owned HEAD is readable by us, so only the ownership rule can refuse it",
                          open(os.path.join(foreign, ".git", "HEAD")).read() == "ref: refs/heads/theirs\n")
                    check("a repository owned by another user shows no branch", branch_of(foreign, **ceil) == "")
                    ours = os.path.join(tmp, "ours-pointing-at-theirs")
                    write(os.path.join(ours, ".git"), f"gitdir: {foreign}/.git\n")
                    check("our .git file pointing at their git directory shows no branch", branch_of(ours, **ceil) == "")
                    # Our own .git directory with a HEAD that root wrote (as after "sudo git switch"):
                    # the file's owner is checked too, not only the directory's.
                    mixed = os.path.join(tmp, "our-dir-their-head")
                    os.makedirs(os.path.join(mixed, ".git"))
                    made = subprocess.run(["sudo", "-n", "sh", "-c", f"printf 'ref: refs/heads/theirs\\n' > '{mixed}/.git/HEAD' "
                                           f"&& chmod a+r '{mixed}/.git/HEAD'"], capture_output=True)
                    check("root-owned HEAD in our directory could be created", made.returncode == 0, repr(made.stderr))
                    if made.returncode == 0:
                        check("a HEAD owned by another user, in our own .git directory, shows no branch", branch_of(mixed, **ceil) == "")
            else:
                why = "this runs as root, so no file is another user's" if os.geteuid() == 0 else "GGCC_E2E_SUDO is not 1"
                print(f"note: {why}; the repository-owned-by-another-user checks did not run here "
                      "(the unit tests in src/os.zig cover the rule; CI runs these too)")

        bad_gitfile = os.path.join(tmp, "badfile")
        write(os.path.join(bad_gitfile, ".git"), "gitdir: //attacker.invalid/share/repo\n" if IS_WIN else "gitdir: /nonexistent/repo\n")
        check("unusable gitdir target shows nothing", branch_of(bad_gitfile, **ceil) == "")

        if IS_WIN:
            check("UNC cwd is refused", branch_of(r"\\localhost\c$\Users", **ceil) == "")
            check("device path cwd is refused", branch_of("\\\\?\\" + plain, **ceil) == "")
        else:
            fifo = os.path.join(tmp, "fifo")
            os.makedirs(os.path.join(fifo, ".git"))
            os.mkfifo(os.path.join(fifo, ".git", "HEAD"))
            check("a FIFO named HEAD does not hang", branch_of(fifo, **ceil) == "")
            link = os.path.join(tmp, "devzero")
            os.makedirs(os.path.join(link, ".git"))
            os.symlink("/dev/zero", os.path.join(link, ".git", "HEAD"))
            check("a HEAD symlinked to a device is not read", branch_of(link, **ceil) == "")

        home = plain
        code, out, _ = run(RELEASE, payload(cwd=os.path.join(plain, "src")), ["--segments=cwd"],
                           env=base_env(**{"USERPROFILE" if IS_WIN else "HOME": home}))
        check("home prefix becomes ~", out.decode() == "~" + os.sep + "src\n", repr(out))
    finally:
        if os.environ.get("GGCC_E2E_SUDO") == "1" and not IS_WIN:
            # Root-owned test content cannot be removed by rmtree.
            subprocess.run(["sudo", "-n", "rm", "-rf", os.path.join(tmp, "foreign")], capture_output=True)
        shutil.rmtree(tmp, ignore_errors=True)


def main():
    for exe in (RELEASE, HOOKS):
        if not os.path.exists(exe):
            sys.exit(f"missing {exe}: run tools/build.sh first")
    for test in (test_fixtures, test_bad_input, test_arguments, test_flag_set, test_shell_wrapper, test_git,
                 test_hooks_build, test_linux_golden, test_stdin_delivery, test_console):
        test()
    if failures:
        print(f"{len(failures)} of {count} checks FAILED")
        sys.exit(1)
    print(f"all {count} end-to-end checks passed ({TARGET}{', under ' + ' '.join(RUNNER) if RUNNER else ''})")


if __name__ == "__main__":
    main()
