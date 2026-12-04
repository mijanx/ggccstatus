"""Regenerate or check tests/golden/*.txt from the golden cases in tests/cases.zig.

  python -I tools/golden.py            rewrite the golden files (review the diff before committing)
  python -I tools/golden.py --check    exit 1 if any file differs or is stale
  python -I tools/golden.py --show     print every case with escapes made visible
"""
import os
import shutil
import subprocess
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
GOLDEN = os.path.join(ROOT, "tests", "golden")


def bash():
    """Git Bash on Windows (a bare "bash" there can resolve to the WSL launcher in System32)."""
    if os.name == "nt":
        git_bash = r"C:\Program Files\Git\bin\bash.exe"
        if os.path.exists(git_bash):
            return git_bash
    found = shutil.which("bash")
    if not found:
        sys.exit("bash not found")
    return found


def zig():
    out = subprocess.run([bash(), "tools/get-zig.sh"], cwd=ROOT, capture_output=True, text=True, check=True)
    return out.stdout.strip().splitlines()[-1]


def generate():
    exe = os.path.join(ROOT, "zig-out", "golden_gen" + (".exe" if os.name == "nt" else ""))
    os.makedirs(os.path.dirname(exe), exist_ok=True)
    subprocess.run(
        [bash(), "-c", f'"{zig()}" build-exe golden_gen.zig -O ReleaseSafe -fsingle-threaded '
                       f'--cache-dir .zig-cache --global-cache-dir .zig-cache/global -femit-bin=zig-out/golden_gen'
                       + (".exe" if os.name == "nt" else "")],
        cwd=ROOT, check=True)
    data = subprocess.run([exe], capture_output=True, check=True).stderr
    cases = {}
    pos = 0
    while pos < len(data):
        nl = data.index(b"\n", pos)
        tag, name, length = data[pos:nl].decode("ascii").split(" ")
        assert tag == "###", data[pos:nl]
        start = nl + 1
        cases[name] = data[start:start + int(length)]
        assert len(cases[name]) == int(length), f"short record for {name}"
        pos = start + int(length)
    return cases


def main():
    mode = sys.argv[1] if len(sys.argv) > 1 else "--write"
    if mode not in ("--write", "--check", "--show"):
        sys.exit(__doc__)
    cases = generate()
    os.makedirs(GOLDEN, exist_ok=True)
    existing = {f[:-4] for f in os.listdir(GOLDEN) if f.endswith(".txt")}
    if mode == "--show":
        sys.stdout.reconfigure(encoding="utf-8")
        for name, out in cases.items():
            print(f"{name}:")
            print("  " + out.decode("utf-8").replace("\x1b", "\\e").rstrip("\n").replace("\n", "\n  "))
        return
    bad = []
    for name, out in cases.items():
        path = os.path.join(GOLDEN, name + ".txt")
        old = open(path, "rb").read() if os.path.exists(path) else None
        if old != out:
            bad.append(name)
            if mode == "--write":
                with open(path, "wb") as fh:
                    fh.write(out)
    stale = sorted(existing - set(cases))
    if mode == "--write":
        for name in stale:
            os.remove(os.path.join(GOLDEN, name + ".txt"))
        print(f"{len(cases)} cases; rewrote {len(bad)}; removed {len(stale)} stale")
    else:
        if bad or stale:
            print("golden mismatch:", ", ".join(bad), "stale:", ", ".join(stale))
            sys.exit(1)
        print(f"{len(cases)} golden files up to date")


if __name__ == "__main__":
    main()
