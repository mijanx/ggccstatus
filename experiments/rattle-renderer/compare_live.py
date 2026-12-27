"""Run the Rattle or the Blood status line and the Zig one on the same random JSON, flags, environment and repositories.

  python3 -I compare_live.py PORT_HOOKS ZIG_HOOKS [--count N] [--seed S] [--jobs J]

Both are the test builds, whose clock GGCC_TEST_NOW sets. Exits 1 if any output, error output or status differs.
For --help and --version, where the programs name themselves differently, only the start of the output is compared.
"""
import argparse
import json
import os
import random
import shutil
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

NOW = 1796341000
FIXTURES = os.path.join(os.path.dirname(os.path.dirname(os.path.dirname(os.path.abspath(__file__)))), "fixtures")
NUMBERS = ["0", "-0", "5", "23.5", "23.49", "49.5", "79.4999", "100", "250", "-1", "1e2", "1.5E1", "5e-1", "1e999", "-1e999", "1e-999",
           "0.49999999999999994", "0.5", "123456789012345678901234567890e-28", "0.00000000000000000000000012e25", "1e15", "1e15000",
           "999999999999999.5", "1000000000000001", "1.796355e9", "17963550000e-1", "1e12", "1000000000001", "01",
           "1e+3", "1e-2", "3293507", "9007199254740993", "4.35e1", "null", "true", '"7"', "[1]", "{}", "18446744073709551616"]
BAD_NUMBERS = ["1.", ".5", "-", "1e", "+1", "1.5.2", "12a", "--1", "1e+", "0x1"]
WORDS = ["a", "main", "/", "\\\\", "\\/", " ", "é", "项", "😀", "\\u00e9", "\\ud83d\\ude00", "\\ud83d", "\\udc00x", "\\u202e", "\\u0000", "\\u001b[31m",
         "\\n", "\\t", "\\b", "\\f", "\\r", '\\"', "\u200b", ".claude", "feature", "-", "\\uD83Dx", "e\u0301", "\x07", "~"]

# How --help and --version start: the two programs name themselves differently.
NAMES = {(b"ggccstatus (Rattle exp", b"ggccstatus - sta"), (b"ggccstatus 1.1.0-rattl", b"ggccstatus 1.1.0"),
         (b"ggccstatus (Blood expe", b"ggccstatus - sta"), (b"ggccstatus 1.1.0-blood", b"ggccstatus 1.1.0"),
         (b"ggccstatus (C experime", b"ggccstatus - sta"), (b"ggccstatus 1.1.0-c-exp", b"ggccstatus 1.1.0"),
         (b"ggccstatus (C++ experi", b"ggccstatus - sta"), (b"ggccstatus 1.1.0-cpp-e", b"ggccstatus 1.1.0"),
         (b"ggccstatus (assembly e", b"ggccstatus - sta"), (b"ggccstatus 1.1.0-asm-e", b"ggccstatus 1.1.0")}


def text(r):
    if r.random() < .01:
        return r.choice(['"\\u12"', '"\\q"', '"a', '"\\uD83D\\u00"'])
    size = r.choice([0, 1, 2, 3, 5, 9, 30, 200 if r.random() < .1 else 4])
    return '"' + "".join(r.choice(WORDS if r.random() < .5 else WORDS[:4]) for _ in range(size)) + '"'


def number(r):
    kind = r.random()
    if kind < .01:
        return r.choice(BAD_NUMBERS)
    if kind < .45:
        return r.choice(NUMBERS)
    if kind < .7:
        return str(r.randrange(0, 101))
    if kind < .8:
        return repr(r.uniform(0, 101))
    if kind < .9:
        return repr(NOW + r.uniform(-1000, 700000))
    return "".join(r.choice("0123456789") for _ in range(r.randrange(1, 25))) + r.choice(["", ".5", "." + str(r.randrange(10**9)), f"e{r.randrange(-30, 30)}"])


def junk(r, depth=0):
    kind = r.randrange(6)
    if kind == 0 and depth < 20:
        return "[" + ",".join(junk(r, depth + 1) for _ in range(r.randrange(3))) + "]"
    if kind == 1 and depth < 20:
        return "{" + ",".join(f'"k{i}":{junk(r, depth + 1)}' for i in range(r.randrange(3))) + "}"
    if kind == 2:
        deep = r.choice([3, 12, 13, 14, 15, 16])
        return "[" * deep + "]" * deep
    return r.choice([text, number])(r) if kind < 5 else r.choice(["null", "true", "false"])


def section(r, members):
    if r.random() < .06:
        return junk(r)
    out = []
    for name, make in members:
        for _ in range(r.choice([0, 1, 1, 1, 1, 1, 1, 2])):
            out.append(f'"{name}":{(junk if r.random() < .05 else make)(r)}')
    if r.random() < .3:
        out.append(f'"other":{junk(r)}')
    r.shuffle(out)
    space = r.choice(["", "", " ", "\r\n\t"])
    return "{" + space + ("," + space).join(out) + space + "}"


def document(r, folders):
    if r.random() < .15:
        with open(os.path.join(FIXTURES, r.choice(sorted(os.listdir(FIXTURES)))), "rb") as file:
            data = file.read()
    else:
        # Half of the good reset times are near the edges of the two windows, where the pace marker and the countdown change.
        near = lambda r: r.choice([0, 0, 9000, 18000, 18060, 302400, 604800, 604860]) + r.randrange(-130, 131)
        reset = lambda r: repr(NOW + r.choice([near(r), r.randrange(-100, r.choice([18100, 700000]))])) if r.random() < .8 else number(r)
        window = lambda r: section(r, [("used_percentage", number), ("resets_at", reset)])
        path = lambda r: json.dumps(r.choice(folders)) if r.random() < .7 else text(r)
        data = section(r, [
            ("cwd", path), ("version", text), ("model", lambda r: section(r, [("id", text), ("display_name", text)])),
            ("effort", lambda r: section(r, [("level", text)])), ("workspace", lambda r: section(r, [("current_dir", path)])),
            ("worktree", lambda r: section(r, [("branch", text)]) if r.random() < .2 else "null"),
            ("cost", lambda r: section(r, [("total_lines_added", number), ("total_lines_removed", number), ("total_duration_ms", number)])),
            ("context_window", lambda r: section(r, [("used_percentage", number)])),
            ("rate_limits", lambda r: section(r, [("five_hour", window), ("seven_day", window)]))]).encode("utf-8", "surrogatepass")
    damage = r.random()
    if damage < .08:
        data = data[:r.randrange(len(data) + 1)]
    elif damage < .16 and data:
        at = r.randrange(len(data))
        data = data[:at] + bytes([r.choice(b'"{}[]:,\\0a\x00\xff\xe2\n')]) + data[at + r.randrange(2):]
    elif damage < .18:
        data = b"\xef\xbb\xbf" + data
    elif damage < .19:
        data = b" " * r.randrange(60000, 66000) + data
    elif damage < .20:
        data = r.randbytes(r.randrange(300))
    return data


def flags(r):
    choices = ["--lines=2", "--lines=1", "--color=256", "--color=true", "--color=none", "--color=16", "--color=auto", "--bar=0", "--bar=4", "--bar=16",
               "--ascii", "--padding=2", "--padding=8", "--no-git", "--segments=ctx+5h+7d", "--segments=cwd+branch", "--segments=model+effort+profile",
               "--segments=lines+elapsed+version+ctx", "--segments=", "--segments=ctx+", "--bar=3", "--bar=017", "--bar=0016", "--nope", "--", "x", "--version=1",
               "--ascii=", "--lines", "--segments=" + "+".join(["ctx"] * r.choice([5, 29, 30, 31])), "--é=1", "--help", "--version"]
    weights = [3] * (len(choices) - 2) + [.1, .1]
    return r.choices(choices, weights, k=r.choice([0, 0, 0, 1, 1, 2, 3, 34 if r.random() < .05 else 1]))


def environment(r, folders):
    env = {"GGCC_TEST_NOW": str(NOW)}
    if r.random() < .8:
        env["COLUMNS"] = r.choice([str(r.randrange(1, 220)), "200", "0", "banana", "99999", "100000", "0080", "", "1" * 19])
    for name, values, chance in (("NO_COLOR", ["1", "", "x" * 50], .3), ("HOME", [*folders, "", "/", "/" + "h" * 1100], .7),
                                 ("CLAUDE_CONFIG_DIR", ["/x/.claude", "/x/.claude-work", "/y/other/", "", "/", "/z/.claude-é"], .5),
                                 ("GIT_DIR", [".git", "", *folders, folders[0] + "/.git", "/nowhere", "g" * 1100, "g" * r.randrange(960, 1024)], .15),
                                 ("GIT_CEILING_DIRECTORIES", [folders[0], ":".join(folders[:3]), folders[1] + "/", "", "relative", "/" + "c" * 1100], .3)):
        if r.random() < chance:
            env[name] = r.choice([value for value in values if "\0" not in value])
    return env


def write(path, data):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    with open(path, "wb") as file:
        file.write(data)


def repositories(top):
    """Working directories: in repositories of every kind, and outside."""
    heads = {"plain": b"ref: refs/heads/main\n", "crlf": b"\r\n ref: \trefs/heads/feature/x\r\n", "hash": b"0123abcdef" * 4, "hash256": b"0123ABCDEF" * 6 + b"0123\n",
             "tag": b"ref: refs/tags/v1", "reftable": b"ref: refs/heads/.invalid\n", "empty": b"", "space": b"ref: refs/heads/a b", "odd": b"0123abc",
             "long": b"ref: refs/heads/" + b"b" * 300, "full": b"ref: refs/heads/topic" + b" " * 491, "over": b"ref: refs/heads/topic" + b" " * 492,
             "hostile": b"ref: refs/heads/\x1b[31mred\x07\xe2\x80\xaeevil", "bytes": b"ref: refs/heads/\xff\xc3\x28", "notref": b"ref:refs/heads/tight"}
    folders = []
    for name, head in heads.items():
        write(f"{top}/{name}/.git/HEAD", head)
        os.makedirs(f"{top}/{name}/src/deep")
        folders += [f"{top}/{name}", f"{top}/{name}/src/deep/"]
    for name, target in {"wt": f"gitdir: {top}/plain/.git\n", "rel": "gitdir: ../crlf/.git", "bad": "nothing", "none": "gitdir:", "gone": "gitdir: /nowhere",
                         "wide": f"gitdir: {top}/plain/.git" + " " * 1100}.items():
        write(f"{top}/{name}/.git", target.encode())
        folders.append(f"{top}/{name}")
    os.makedirs(f"{top}/pipe/.git")
    os.mkfifo(f"{top}/pipe/.git/HEAD")
    os.makedirs(f"{top}/device/.git")
    os.symlink("/dev/zero", f"{top}/device/.git/HEAD")
    deep = f"{top}/plain" + "/d" * 40
    os.makedirs(deep)
    folders += [f"{top}/pipe", f"{top}/device", deep, deep[:-20], f"{top}/plain/.git/HEAD/x", f"{top}/missing/place", "/", "relative", "/" + "x" * 1030, "/tmp\0a"]
    return folders


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("rattle")
    parser.add_argument("zig")
    parser.add_argument("--count", type=int, default=20000)
    parser.add_argument("--seed", type=int, default=1)
    parser.add_argument("--jobs", type=int, default=6)
    options = parser.parse_args()
    programs = [os.path.abspath(options.rattle), os.path.abspath(options.zig)]
    top = os.path.realpath(tempfile.mkdtemp(prefix="ggcc-compare-"))
    try:
        folders = repositories(top)

        def one(index):
            r = random.Random(options.seed * 10**9 + index)
            data, arguments, env = document(r, folders), flags(r), environment(r, folders)
            results = [subprocess.run([p, *arguments], input=data, capture_output=True, env=env, timeout=30) for p in programs]
            (a, b) = [(p.returncode, p.stdout, p.stderr) for p in results]
            named = (a[1][:22], b[1][:16]) in NAMES
            same = a == b or named and (a[0], a[2]) == (b[0], b[2])
            return same, (b"!json" in b[1], b"!flag" in b[1], named), None if same else (index, arguments, env, data, a, b)

        with ThreadPoolExecutor(options.jobs) as pool:
            results = list(pool.map(one, range(options.count), chunksize=1))
    finally:
        shutil.rmtree(top)
    bad = [detail for same, _, detail in results if not same]
    print(f"{'FAIL' if bad else 'ok  '} seed {options.seed}: {len(results)} runs of both programs, {len(bad)} differ "
          f"({sum(k[0] for _, k, _ in results)} with malformed JSON, {sum(k[1] for _, k, _ in results)} with a bad flag, "
          f"{sum(k[2] for _, k, _ in results)} --help or --version)")
    for index, arguments, env, data, a, b in bad[:4]:
        print(f"  case {index} {arguments} {env}\n    {data[:600]!r}\n    port   {a}\n    zig    {b}")
    sys.exit(bool(bad))


if __name__ == "__main__":
    main()
