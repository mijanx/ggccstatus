"""Break the renderer on purpose, and check that the proved build refuses each broken version.

  python3 -I refuses.py SCRATCH_FOLDER

It works on a copy in SCRATCH_FOLDER, which must not exist yet. Exits 1 if a broken version builds, if one
fails for another reason than an open goal or a failed proof, or if the unbroken copy fails.
"""
import os
import re
import shutil
import subprocess
import sys

HERE = os.path.dirname(os.path.abspath(__file__))
LINE, TEXT, RENDER, TABLES = (f"statusline/src/{name}.rt" for name in ("line", "text", "render", "tables"))
SCAN = "statusline/src/scan.rt"
ENCODING, TERMINAL = "statusline/specs/Encoding.antt", "statusline/specs/Terminal.antt"

# What is broken, then the edits: file, old text, new text. Each old text occurs once.
BROKEN = [
    ("unsafe characters are not dropped", [(LINE, "if is_unsafe(code) || self.width > WIDEST {", "if self.width > WIDEST {")]),
    ("U+202A to U+202E are missing from the code's table", [(TABLES, "(0x202A, 0x202E), ", ""), (TABLES, "[(u32, u32); 17]", "[(u32, u32); 16]")]),
    ("Hangul counts as one column", [(TABLES, "(0xAC00, 0xD7A3), ", ""), (TABLES, "[(u32, u32); 42]", "[(u32, u32); 41]")]),
    ("the cut ignores the next character's width", [(LINE, "if kept.width + char_width(cell.code) > most {", "if kept.width > most {")]),
    ("a three-byte character has the wrong first byte", [(LINE, "(224 + code / 4096)", "(225 + code / 4096)")]),
    ("green ends in J, in the code only", [(LINE, 'GREEN => b"\\x1b[32m"', 'GREEN => b"\\x1b[32J"')]),
    ("green ends in J, in the code and in the private spec", [(LINE, 'GREEN => b"\\x1b[32m"', 'GREEN => b"\\x1b[32J"'), (ENCODING, "[ 27, 91, 51, 50, 109 ]", "[ 27, 91, 51, 50, 74 ]")]),
    ("a long line is not dropped", [(LINE, "if out.len() <= room { out } else { Vec::new() }", "out")]),
    ("the room is larger than the claim", [(RENDER, "const ROOM: usize = 4080;", "const ROOM: usize = 4096;")]),
    ("the last newline is missing", [(RENDER, "    out.push(10);\n    out\n}", "    out\n}")]),
    ("the reserve is forgotten", [(RENDER, "(columns - reserve) as usize", "columns as usize")]),
    ("the truncation level never rises", [(RENDER, "        level += 1;\n", "")]),
    ("the terminal model takes a screen clear for a colour", [(TERMINAL, "(cond (eqb byte 109) (shown ground rest)", "(cond (eqb byte 109 || eqb byte 74) (shown ground rest)")]),
    ("the JSON scanner reads past the end", [(SCAN, "if self.at < self.data.len() { byte(self.data, self.at) as u16 } else { END }", "self.data[self.at] as u16")]),
    ("the room for the second line can underflow", [(RENDER, "(ROOM - 1).saturating_sub(out.len())", "(ROOM - 1) - out.len()")]),
]


def build(folder):
    run = subprocess.run(["bazel", "build", "--jobs=16", "--noshow_progress", "//statusline"], cwd=folder,
                         stdout=subprocess.PIPE, stderr=subprocess.STDOUT, text=True, errors="replace")
    return run.returncode, run.stdout


def main():
    folder = os.path.abspath(sys.argv[1])
    shutil.copytree(HERE, folder, symlinks=True, ignore=shutil.ignore_patterns("bazel-*", "*.lock"))
    status, output = build(folder)
    print("ok   the unbroken copy builds" if status == 0 else "FAIL the unbroken copy\n" + output[-3000:], flush=True)
    good = status == 0
    for name, edits in BROKEN if good else []:
        kept = {}
        for file, old, new in edits:
            path = os.path.join(folder, file)
            with open(path) as source:
                text = source.read()
            kept.setdefault(path, text)
            if text.count(old) != 1:
                raise SystemExit(f"{name}: the text to replace occurs {text.count(old)} times in {file}")
            with open(path, "w") as source:
                source.write(text.replace(old, new))
        status, output = build(folder)
        goals = re.findall(r"^    goal ([^ ,]+)", output, re.M)
        proofs = re.findall(r"^error: (.*)\n *--> (\S+/(?:proofs|specs)/\S+)", output, re.M)
        refused = status != 0 and bool(goals or proofs)
        good = good and refused
        why = "open: " + ", ".join(goals) if goals else "; ".join(f"{at}: {what[:90]}" for what, at in proofs[:2])
        print(f"{'ok  ' if refused else 'FAIL'} {name}\n       {why or output[-1500:]}", flush=True)
        for path, text in kept.items():
            with open(path, "w") as source:
                source.write(text)
    print("every broken version is refused" if good else "NOT AS EXPECTED")
    sys.exit(not good)


if __name__ == "__main__":
    main()
