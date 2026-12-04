"""End-to-end tests of the built binaries (run tools/build.sh first).

  python -I tools/e2e.py [--target x86_64-windows]

Runs the release binary as a real process: stdin handling, arguments, environment, the git
branch reader on real directory trees, and the shell wrapper Claude Code uses.
"""
import json
import os
import platform
import shutil
import subprocess
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
IS_WIN = os.name == "nt"


def host_target():
    arch = {"amd64": "x86_64", "x86_64": "x86_64", "arm64": "aarch64", "aarch64": "aarch64"}[platform.machine().lower()]
    return f"{arch}-{'windows' if IS_WIN else 'linux'}"


TARGET = sys.argv[sys.argv.index("--target") + 1] if "--target" in sys.argv else host_target()
EXT = ".exe" if TARGET.endswith("windows") else ""
RELEASE = os.path.join(ROOT, "zig-out", "bin", f"ggccstatus-{TARGET}{EXT}")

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
    p = subprocess.run([exe, *args], input=stdin, capture_output=True, env=env or base_env(), cwd=cwd, timeout=30)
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


def test_fixtures():
    for f in sorted(os.listdir(os.path.join(ROOT, "fixtures"))):
        if not f.endswith(".json"):
            continue
        code, out, err = run(RELEASE, fixture(f))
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
    code, out, _ = run(RELEASE, b"")
    check("empty stdin gives the fallback line", out == b"ggccstatus !json\n", repr(out))
    # The oversized document is cut at 64 KiB, so its late field must not appear.
    code, out, _ = run(RELEASE, cases["oversized valid document"])
    check("input beyond the buffer is discarded", b"Late" not in out, repr(out))


def test_arguments():
    """Arguments reach the flag parser on both platforms (the flag set itself is tested in phase 5)."""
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
    PLAN.md 2.4), /bin/sh on Linux. PowerShell pass-through is tested with the flag set in phase 5."""
    data = fixture("01-plain-rl-ctx-prompted-cache.json")
    exe = RELEASE.replace("\\", "/")
    if IS_WIN:
        shell = os.environ.get("GGCC_BASH", r"C:\Program Files\Git\bin\bash.exe")
        if not os.path.exists(shell):
            check("Git Bash is available for the shell-wrapper test", False, f"not found: {shell} (set GGCC_BASH)")
            return
    else:
        shell = "/bin/sh"
    direct = run(RELEASE, data, ["--lines=2", "--segments=ctx+5h+7d+model", "--bar=12"])
    p = subprocess.run([shell, "-c", f"{exe} --lines=2 --segments=ctx+5h+7d+model --bar=12"], input=data,
                       capture_output=True, env=base_env(), timeout=30)
    check("shell wrapper gives the same output as a direct run", p.returncode == 0 and p.stdout == direct[1] and b"!flag" not in p.stdout,
          repr((p.stdout, direct[1])))


def write(path, text):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "w", encoding="utf-8", newline="\n") as fh:
        fh.write(text)


def branch_of(cwd, args=(), **env):
    code, out, err = run(RELEASE, payload(cwd=cwd, model={"display_name": "M"}), ["--segments=branch+model", *args], env=base_env(**env))
    check(f"git run in {os.path.basename(cwd)} exits cleanly", code == 0 and one_line(out), repr((code, out, err)))
    text = out.decode("utf-8").rstrip("\n")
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
    if not os.path.exists(RELEASE):
        sys.exit(f"missing {RELEASE}: run tools/build.sh first")
    for test in (test_fixtures, test_bad_input, test_arguments, test_shell_wrapper, test_git):
        test()
    if failures:
        print(f"{len(failures)} of {count} checks FAILED")
        sys.exit(1)
    print(f"all {count} end-to-end checks passed ({TARGET})")


if __name__ == "__main__":
    main()
