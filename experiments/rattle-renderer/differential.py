"""Compare a renderer that reads frames with the Zig renderer.

  python3 -I differential.py PROGRAM [--random N] [--seeds A,B,..] [--codepoints]

Golden cases are compared with the committed tests/golden/*.txt, and not only with what Zig prints now.
Exits 1 on any mismatch.
"""
import argparse
import os
import struct
import subprocess
import sys
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
ROOT = os.path.dirname(os.path.dirname(HERE))
HELPERS = os.path.join(os.path.dirname(HERE), "zig-helpers")
ORACLE = os.path.join(ROOT, "zig-out", "helpers", "rattle_oracle")
GOLDEN = os.path.join(ROOT, "tests", "golden")
# Golden files that are not renderings: this one is a constant of the panic handler.
NOT_RENDERED = {"state-internal-panic"}


def build_oracle():
    sources = [os.path.join(HELPERS, name) for name in os.listdir(HELPERS)]
    for folder in ("src", "tests", "fixtures"):
        sources += [os.path.join(ROOT, folder, name) for name in os.listdir(os.path.join(ROOT, folder))]
    if os.path.exists(ORACLE) and os.path.getmtime(ORACLE) > max(map(os.path.getmtime, sources)):
        return
    subprocess.run(["bash", os.path.join(HELPERS, "build.sh")], check=True)


def chunks(data):
    at = 0
    while at < len(data):
        (size,) = struct.unpack_from("<I", data, at)
        at += 4
        if at + size > len(data):
            raise SystemExit("truncated stream")
        yield data[at:at + size]
        at += size


def oracle(*args):
    run = subprocess.run([ORACLE, *map(str, args)], stderr=subprocess.PIPE, check=True)
    parts = list(chunks(run.stderr))
    if not parts or len(parts) % 3:
        raise SystemExit("the oracle gave no whole records")
    return list(zip(parts[0::3], parts[1::3], parts[2::3]))


def compare(program, label, records, expected):
    data = b"".join(struct.pack("<I", len(frame)) + frame for _, frame, _ in records)
    run = subprocess.run([program], input=data, stdout=subprocess.PIPE, stderr=subprocess.PIPE, timeout=600)
    actual = list(chunks(run.stdout)) if run.returncode == 0 else []
    bad = []
    if run.returncode != 0 or len(actual) != len(records):
        bad.append(f"status {run.returncode}, {len(actual)} outputs for {len(records)} frames: {run.stderr[:300]!r}")
    for (name, frame, _), got, want in zip(records, actual, expected):
        if got != want:
            bad.append(f"{name.decode()}\n    frame {frame[:120].hex()}\n    want  {want!r}\n    got   {got!r}")
    print(f"{'FAIL' if bad else 'ok  '} {label}: {len(records)} compared, {len(bad)} mismatches", flush=True)
    for line in bad[:3]:
        print("  " + line)
    return not bad


def golden(program):
    records = oracle("golden")
    names = [name.decode() for name, _, _ in records]
    files = {name[:-4] for name in os.listdir(GOLDEN) if name.endswith(".txt")}
    if files - set(names) != NOT_RENDERED or set(names) - files:
        print("FAIL the golden files and the cases differ:", sorted(files ^ set(names)))
        return False
    expected = []
    for name in names:
        with open(os.path.join(GOLDEN, name + ".txt"), "rb") as file:
            expected.append(file.read())
    return compare(program, "golden files", records, expected)


def against_zig(program, label, *args):
    records = oracle(*args)
    return compare(program, label, records, [want for _, _, want in records])


def main():
    parser = argparse.ArgumentParser()
    parser.add_argument("program")
    parser.add_argument("--random", type=int, default=20000, help="random frames for each seed")
    parser.add_argument("--seeds", default="1,2,3,4")
    parser.add_argument("--codepoints", action="store_true", help="also every Unicode code point")
    options = parser.parse_args()
    build_oracle()
    program = os.path.abspath(options.program)
    jobs = [(golden, program)]
    for seed in options.seeds.split(","):
        jobs.append((against_zig, program, f"random, seed {seed}", "random", seed, options.random))
    if options.codepoints:
        step = 0x8000
        for start in range(0, 0x110000, step):
            jobs.append((against_zig, program, f"code points from {start:#x}", "codepoints", start, start + step))
    with ThreadPoolExecutor(6) as pool:
        results = list(pool.map(lambda job: job[0](*job[1:]), jobs))
    print("all equal" if all(results) else "MISMATCHES")
    sys.exit(not all(results))


if __name__ == "__main__":
    main()
