"""System-call gates for a built Linux binary (PLAN.md section 4, rules 1 and 2, and section 5).
Called by tools/linux-gates.sh, which checks static linking and the tools first.

  python3 -I tools/linux-gates.py <binary> <output directory>

First a source check, deny by default: outside their tests, the files in src/ may use only the
parts of std that do no I/O, only src/os.zig may name std.os.linux, and it may use from it only
the allowlisted calls. A trace only shows the paths it ran; this covers code no scenario reaches.
It is textual, so it is a strong tripwire rather than a proof; the traces are the proof for the
paths they run.

Then it traces one render with strace in every scenario below: inside a repository, from a
subdirectory, through a linked worktree's .git file, through GIT_DIR, outside any repository, with
--no-git, with every flag, on malformed, empty and oversized input, with a bad flag, for
--version, with stdin on a terminal, and with a non-blocking socket as stdin. In every scenario:

  - every system call is on the allowlist: no network, no second process, no memory mapping;
  - there is exactly one execve, and the one ioctl allowed is the terminal check on stdin;
  - the only paths examined or opened are named .git or HEAD (the files section 5 allows), every
    open is read-only, and with --no-git there are none at all;
  - the only write is to stdout, and the line shows what the scenario is meant to exercise (the
    branch, the !json or !flag marker, the help text), so a trace of the wrong path cannot pass.

Writes each scenario's payload, trace, output and per-call counts into the output directory, plus
a summary table (summary.md).
"""
import collections
import os
import pty
import re
import shutil
import socket
import subprocess
import sys
import tempfile
import time

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ALLOWED = {"execve", "prlimit64", "ioctl", "read", "write", "statx", "openat", "close", "clock_gettime",
           "geteuid", "ppoll", "exit_group"}
BRANCH = "ggcc-gates-branch"
TOPIC = "ggcc-gates-topic"
# Outside its tests, src/os.zig may call these std.os.linux functions and no others: the allowlist,
# less the two calls std's startup code makes (execve is the kernel's, prlimit64 std's).
SOURCE_ALLOWED = ALLOWED - {"execve", "prlimit64"}
CALL = re.compile(r"^(?:\d+ +)?([a-z_0-9]+)\((.*)$")
PATH_ARG = re.compile(r'^(?:\d+ +)?(?:openat|statx)\((?:AT_FDCWD|\d+), "((?:[^"\\]|\\.)*)"')


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as fh:
        fh.write(data)


def payload_for(cwd):
    """The shared generator in tools/payload.py (loaded by path: this runs with python -I)."""
    import importlib.util
    spec = importlib.util.spec_from_file_location("ggcc_payload", os.path.join(ROOT, "tools", "payload.py"))
    mod = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(mod)
    return mod.payload_for(cwd)


# The source check. Outside the tests, code may use only these parts of std, none of which does
# I/O; src/os.zig may in addition name std.os.linux, once, as `linux`, and use from it only the
# functions on the allowlist and the plain types and constants below.
STD_ALLOWED = ("std.mem.", "std.ascii.", "std.fmt.bufPrint", "std.math.", "std.unicode.", "std.debug.assert",
               "std.Options", "std.process.Init")
LINUX_TYPES = {"timespec", "pollfd", "fd_t", "pid_t"}
LINUX_CONSTANTS = {"AT", "S", "POLL", "Statx"}
TEST_MARKER = "const testing = std.testing;"
DECL = re.compile(r"(?:^|;)\s*(?:(?:pub|export|extern|inline|noinline|threadlocal|comptime)\s+)*(?:fn|const|var)\s+([A-Za-z_][A-Za-z0-9_]*)", re.M)


def scrub(text):
    """Blanks out comments, and replaces every string and character literal (and every line of a
    multi-line string) with a numbered placeholder, so that nothing inside a literal can look like
    code and no code can hide behind something that looks like a literal. Line breaks are kept.
    Returns (code, literals)."""
    out, lits = [], []
    i, n = 0, len(text)
    while i < n:
        ch = text[i]
        if text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("\\\\", i):  # a line of a multi-line string literal
            j = text.find("\n", i)
            j = n if j < 0 else j
            lits.append(text[i + 2:j])
            out.append(f'"L{len(lits) - 1}"')
            i = j
        elif ch in "\"'":
            j = i + 1
            while j < n and text[j] != ch and text[j] != "\n":
                j += 2 if text[j] == "\\" else 1
            lits.append(text[i + 1:j])
            out.append(f'{ch}L{len(lits) - 1}{ch}')
            i = j + 1
        else:
            out.append(ch)
            i += 1
    return "".join(out), lits


def top_level(code):
    """The parts of `code` at brace depth 0, other parts replaced by spaces (line breaks kept)."""
    depth, out = 0, []
    for ch in code:
        if ch == "{":
            depth += 1
            out.append(" ")
        elif ch == "}":
            depth -= 1
            out.append(" ")
        else:
            out.append(ch if depth == 0 or ch == "\n" else " ")
    return "".join(out)


def source_gate():
    """Returns a list of problems in src/: operating-system access outside os.zig, or through
    anything but the allowlisted calls. A textual check of the ordinary and the known evasive
    spellings, not a proof: comptime reflection can build names a text check never sees, which is
    why it bans the reflection builtins outright and why the traces remain the enforcement."""
    problems = []
    src = os.path.join(ROOT, "src")
    for name in sorted(os.listdir(src)):
        if not name.endswith(".zig"):
            continue
        where = f"src/{name}"
        code, lits = scrub(open(os.path.join(src, name), encoding="utf-8").read())
        # Whitespace around a dot does not change what Zig sees: `std .os` is `std.os`.
        code = re.sub(r"\s*\.\s*(?=[A-Za-z_@])", ".", code)

        # Test code follows the marker and may create files to test against. The split cannot be
        # used to hide production code: one marker, at the top level; nothing after it is public;
        # nothing declared at the top level after it is named before it.
        if code.count(TEST_MARKER) > 1:
            problems.append(f"{where}: the test marker appears more than once")
            continue
        prod, tests = (code.split(TEST_MARKER, 1) + [""])[:2] if TEST_MARKER in code else (code, "")
        if TEST_MARKER in code and not top_level(prod + "X").rstrip().endswith("X"):
            problems.append(f"{where}: the test marker is not at the top level")
        tests_top = top_level(tests)
        if re.search(r"(?<![\w.])(pub|export)\b", tests_top):
            problems.append(f"{where}: a top-level public or exported declaration follows the test marker")
        for decl in set(DECL.findall(tests_top)) | {"testing"}:
            if re.search(rf"(?<![\w.]){decl}\b", prod):
                problems.append(f"{where}: '{decl}' belongs to the tests but is used before the test marker")

        line = lambda pos: prod.count("\n", 0, pos) + 1
        for pat, what in ((r'@"', "a quoted identifier"), (r"@field\b", "@field"), (r"@cImport|@cInclude", "a C import"),
                          (r"(?<![\w.])asm\b", "inline assembly"), (r"@extern\b", "@extern"), (r"\bsyscall[0-6]\b", "a raw system call"),
                          (r"\busingnamespace\b", "usingnamespace")):
            for m in re.finditer(pat, prod):
                problems.append(f"{where}:{line(m.start())} uses {what}")
        for m in re.finditer(r"@import\(([^)]*)\)", prod):
            arg = re.fullmatch(r'\s*"L(\d+)"\s*', m.group(1))
            target = lits[int(arg.group(1))] if arg else None
            if target is None:
                problems.append(f"{where}:{line(m.start())} imports something that is not a plain string")
            elif target not in ("std", "builtin", "root") and not re.fullmatch(r"[a-z_]+\.zig", target):
                problems.append(f"{where}:{line(m.start())} imports {target!r}")
        for m in re.finditer(r"(?<![\w.])extern\b(?!\s+(struct|union|enum)\b)", prod):
            lib = re.match(r'extern\s+"L(\d+)"', prod[m.start():])
            if name != "os.zig" or not lib or lits[int(lib.group(1))] != "kernel32":
                problems.append(f"{where}:{line(m.start())} declares an external function other than kernel32's in os.zig")

        # Every mention of std is the import or a member access on the list.
        for m in re.finditer(r"(?<![\w.@])std\b((?:\.[A-Za-z_][A-Za-z0-9_]*)*)", prod):
            ref = "std" + m.group(1)
            if prod.startswith('std = @import("L', m.start()) or re.match(r'std\s*=\s*@import', prod[m.start():]):
                continue
            if name == "os.zig" and ref == "std.os.linux":
                continue
            if not ref.startswith("std.") or not any(ref == a.rstrip(".") or ref.startswith(a if a.endswith(".") else a + ".") or ref == a
                                                     for a in STD_ALLOWED):
                problems.append(f"{where}:{line(m.start())} uses {ref}, which is not on the list of std parts allowed outside tests")
        std_imports = [m for m in re.finditer(r'@import\(\s*"L(\d+)"\s*\)', prod) if lits[int(m.group(1))] == "std"]
        std_decls = re.findall(r'(?:^|;)\s*const std = @import\(\s*"L\d+"\s*\);', prod, re.M)
        if len(std_imports) != len(std_decls) or len(std_decls) > 1:
            problems.append(f"{where}: std is imported other than once, as 'const std = @import(\"std\");'")

        if name == "os.zig":
            if len(re.findall(r"std\.os\.linux\b", prod)) != 1 or not re.search(r"^const linux = std\.os\.linux;$", prod, re.M):
                problems.append(f"{where}: std.os.linux must be named exactly once, as 'const linux = std.os.linux;'")
            for m in re.finditer(r"(?<![\w.])linux\b((?:\.[A-Za-z_][A-Za-z0-9_]*)?)", prod):
                member = m.group(1)[1:]
                if prod.startswith("linux = std.os.linux;", m.start()):
                    continue
                if not member:
                    problems.append(f"{where}:{line(m.start())} uses linux other than as linux.<name>")
                elif member not in SOURCE_ALLOWED and member not in LINUX_TYPES and member not in LINUX_CONSTANTS:
                    problems.append(f"{where}:{line(m.start())} uses linux.{member}, which is not on the allowlist")
        elif re.search(r"(?<![\w.])linux\b", prod):
            problems.append(f"{where}: names linux; only src/os.zig may")
    return problems


def trace(binary, stdin_bytes, args, env, out_dir, name, tty=False, nonblocking=False):
    """Run the binary under strace. Returns (stdout bytes, trace lines)."""
    trace_file = os.path.join(out_dir, f"{name}.strace.txt")
    # Paths need the long string limit; the oversized input would make the trace 8 MiB with it.
    strlen = "64" if len(stdin_bytes) > (1 << 20) else "4096"
    argv = ["strace", "-f", "-s", strlen, "-o", trace_file, binary, *args]
    if nonblocking:
        # A non-blocking socket as stdin, written to only once the trace shows that the program's
        # first read found it empty, so the EAGAIN path is exercised on every run.
        # A trace left by an earlier run in the same directory would end the wait below at once.
        if os.path.exists(trace_file):
            os.remove(trace_file)
        parent, child = socket.socketpair()
        child.setblocking(False)
        proc = subprocess.Popen(argv, stdin=child, stdout=subprocess.PIPE, stderr=subprocess.PIPE, env=env)
        child.close()
        deadline = time.monotonic() + 20
        while time.monotonic() < deadline:
            if os.path.exists(trace_file) and re.search(r"read\(0, .*= -1 EAGAIN", open(trace_file, errors="replace").read()):
                break
            time.sleep(0.01)
        try:
            parent.sendall(stdin_bytes)
            parent.shutdown(socket.SHUT_WR)
        except BrokenPipeError:
            pass
        stdout, stderr = proc.communicate(timeout=60)
        parent.close()
        p = subprocess.CompletedProcess(argv, proc.returncode, stdout, stderr)
    elif tty:
        master, slave = pty.openpty()
        try:
            p = subprocess.run(argv, stdin=slave, capture_output=True, env=env, timeout=60)
        finally:
            os.close(master)
            os.close(slave)
    else:
        stdin_path = os.path.join(out_dir, f"{name}.stdin")
        write(stdin_path, stdin_bytes)
        with open(stdin_path, "rb") as fh:
            p = subprocess.run(argv, stdin=fh, capture_output=True, env=env, timeout=60)
        if len(stdin_bytes) > (1 << 20):
            os.remove(stdin_path)  # 8 MiB of "{" is not worth keeping in the CI artifact
    if p.returncode != 0:
        sys.exit(f"{name}: exit status {p.returncode} under strace: {p.stderr[-300:]!r}")
    write(os.path.join(out_dir, f"{name}.out.txt"), p.stdout)
    return p.stdout, open(trace_file, encoding="utf-8", errors="replace").read().splitlines()


def gate(name, out, lines, expect, files_allowed=True, tty=False, inside=None, must_call=()):
    """Returns (problems, call counts)."""
    problems = []
    counts = collections.Counter()
    for line in lines:
        m = CALL.match(line)
        if not m:
            continue  # "+++ exited with 0 +++" and the like
        call, rest = m.groups()
        counts[call] += 1
        if call not in ALLOWED:
            problems.append(f"system call outside the allowlist: {line}")
        if call == "ioctl":
            want = r"ioctl\(0, TCGETS, .*\) += 0" if tty else r"ioctl\(0, TCGETS, .*\) += -1 ENOTTY"
            if not re.search(want, line):
                problems.append(f"unexpected ioctl: {line}")
        if call == "write" and not re.match(r"^(?:\d+ +)?write\(1, ", line):
            problems.append(f"a write to something other than stdout: {line}")
        if call == "openat" and (not re.search(r"\bO_RDONLY\b", line) or re.search(r"O_WRONLY|O_RDWR|O_CREAT|O_TRUNC|O_APPEND", line)):
            problems.append(f"an open that is not read-only: {line}")
        if call in ("openat", "statx"):
            pm = PATH_ARG.match(line)
            if not pm:
                problems.append(f"could not read the path of: {line}")
                continue
            path = pm.group(1)
            if not files_allowed:
                problems.append(f"--no-git, yet a file was examined: {line}")
            elif path != "" and os.path.basename(path) not in (".git", "HEAD"):
                problems.append(f"a path other than .git or HEAD was examined: {line}")
            elif path != "" and inside and (not os.path.normpath(path).startswith(inside + "/")
                                            or os.path.normpath(path) == os.path.join(inside, ".git")):
                # Strictly below the scenario's directory, which is also the git ceiling: its own
                # .git must not be examined either.
                problems.append(f"a path outside the scenario's directory was examined: {line}")
            elif path == "" and "AT_EMPTY_PATH" not in line:
                problems.append(f"an empty path without AT_EMPTY_PATH: {line}")
    for call in must_call:
        if counts[call] == 0:
            problems.append(f"the trace has no {call}, so the path this scenario exists for was not taken")
    if counts["execve"] != 1:
        problems.append(f"expected exactly one execve, saw {counts['execve']}")
    if not any(re.match(r"^(?:\d+ +)?write\(1, ", line) for line in lines):
        problems.append("the trace shows no write to stdout")
    text = out.decode("utf-8", "replace")
    if expect not in text:
        problems.append(f"the output does not show {expect!r}, so the intended path was not traced: {text[:200]!r}")
    return problems, counts


def main():
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    binary = os.path.abspath(sys.argv[1])
    out_dir = os.path.abspath(sys.argv[2])
    os.makedirs(out_dir, exist_ok=True)
    problems = source_gate()
    for p in problems:
        print(f"FAIL source: {p}")
    if problems:
        sys.exit("linux source gate FAILED")
    print("ok   source: only src/os.zig names the operating system, through allowlisted calls; nothing else uses std I/O")
    work = os.path.realpath(tempfile.mkdtemp(prefix="ggcc-gates-"))
    try:
        repo = os.path.join(work, "repo")
        write(os.path.join(repo, ".git", "HEAD"), f"ref: refs/heads/{BRANCH}\n".encode())
        deep = os.path.join(repo, "src", "deep")
        os.makedirs(deep)
        main_git = os.path.join(repo, ".git", "worktrees", "wt")
        write(os.path.join(main_git, "HEAD"), f"ref: refs/heads/{TOPIC}\n".encode())
        wt = os.path.join(work, "wt")
        write(os.path.join(wt, ".git"), f"gitdir: {main_git}\n".encode())
        nowhere = os.path.join(work, "nowhere", "a")
        os.makedirs(nowhere)

        base = {"PATH": os.environ.get("PATH", "/usr/bin:/bin"), "COLUMNS": "200", "NO_COLOR": "1",
                "GIT_CEILING_DIRECTORIES": work}
        in_repo = payload_for(repo)
        # name, stdin, args, extra environment, text the output must show, files allowed, and stdin:
        # False for a file, True for a terminal, "nonblocking" for a non-blocking socket
        scenarios = [
            ("in-repo", in_repo, [], {}, BRANCH, True, False),
            ("subdirectory", payload_for(deep), [], {}, BRANCH, True, False),
            ("linked-worktree", payload_for(wt), [], {}, TOPIC, True, False),
            ("git-dir-env", payload_for(nowhere), [], {"GIT_DIR": os.path.join(repo, ".git")}, BRANCH, True, False),
            ("no-repository", payload_for(nowhere), [], {}, "Fable 5.2", True, False),
            ("no-git-flag", in_repo, ["--no-git"], {}, "Fable 5.2", False, False),
            ("all-flags", in_repo, ["--lines=2", "--color=true", "--bar=16", "--ascii", "--padding=2",
                                     "--segments=ctx+5h+7d+model+branch"], {"NO_COLOR": None}, BRANCH, True, False),
            ("bad-flag", in_repo, ["--bogus"], {}, "!flag", True, False),
            ("malformed", b"\x00\xff<html>502 Bad Gateway</html>", [], {}, "!json", True, False),
            ("empty-stdin", b"", [], {}, "ggccstatus !json", True, False),
            ("oversized", b"{" * (8 << 20), [], {}, "!json", True, False),
            ("version", b"", ["--version"], {}, "ggccstatus ", True, False),
            ("terminal-stdin", b"", [], {}, "--segments", True, True),
            ("nonblocking-stdin", in_repo, [], {}, BRANCH, True, "nonblocking"),
        ]
        failed = False
        rows = ["| Scenario | System calls | Distinct | Paths examined | Result |", "|---|---|---|---|---|"]
        all_counts = collections.Counter()
        for name, stdin, args, extra, expect, files_allowed, tty in scenarios:
            env = dict(base)
            for k, v in extra.items():
                if v is None:
                    env.pop(k, None)
                else:
                    env[k] = v
            out, lines = trace(binary, stdin, args, env, out_dir, name, tty is True, tty == "nonblocking")
            problems, counts = gate(name, out, lines, expect, files_allowed, tty is True, inside=work,
                                    must_call=("ppoll",) if tty == "nonblocking" else ())
            all_counts.update(counts.keys())
            with open(os.path.join(out_dir, f"{name}.syscalls.txt"), "w", encoding="utf-8") as fh:
                for call, n in sorted(counts.items()):
                    fh.write(f"{n:7d} {call}\n")
            total = sum(counts.values())
            paths = counts["openat"] + counts["statx"]
            rows.append(f"| {name} | {total} | {len(counts)} | {paths} | {'ok' if not problems else 'FAIL'} |")
            print(f"{'ok  ' if not problems else 'FAIL'} {name}: {total} system calls, {paths} path lookups")
            for p in problems:
                print(f"     {p}")
            failed = failed or bool(problems)
        unused = sorted(ALLOWED - set(all_counts))
        rows.append("")
        rows.append(f"Calls seen across all scenarios: {', '.join(sorted(all_counts))}.")
        if unused:
            rows.append(f"On the allowlist but not used by any scenario: {', '.join(unused)}.")
        summary = "\n".join(rows) + "\n"
        with open(os.path.join(out_dir, "summary.md"), "w", encoding="utf-8") as fh:
            fh.write(summary)
        print(summary)
        if failed:
            sys.exit("linux system-call gates FAILED")
        print(f"linux system-call gates passed for {binary} ({len(scenarios)} scenarios)")
    finally:
        shutil.rmtree(work, ignore_errors=True)


if __name__ == "__main__":
    main()
