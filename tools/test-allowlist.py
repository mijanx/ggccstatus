"""The syscall allowlist has one source: ALLOWED in tools/linux-gates.py.

  python3 -I tools/test-allowlist.py
  python3 -I tools/test-allowlist.py --reject-file <path>

PLAN.md and README.md may name that set. They may not enumerate it. An
enumeration of four or more of its names is a second copy, and the check
names any name the copy dropped. At 6780476 the code's ALLOWED included
ppoll and the PLAN.md enumeration did not (review finding O15). The
follow-up sentence that says ppoll was added left the enumeration in place.
"""
import os
import re
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
DOCS = ("PLAN.md", "README.md")
FIX = "The only list is ALLOWED in tools/linux-gates.py. Do not copy it."

# The phase-4 sentence still present at 6780476, after ppoll had joined ALLOWED.
PAST_PLAN = (
    "outside a short allowlist (`execve` once, `prlimit64`, `ioctl` for the console check "
    "added in phase 5, `read`, `write`, `statx`, `openat`, `close`, `clock_gettime`, "
    "`geteuid`, `exit_group`), which is how rules 1 and 2 are enforced there."
)


def allowed_names():
    text = open(os.path.join(ROOT, "tools", "linux-gates.py"), encoding="utf-8").read()
    block = re.search(r"^ALLOWED = \{([^}]+)\}", text, re.M)
    if not block:
        sys.exit("tools/linux-gates.py: ALLOWED = {...} not found")
    names = set(re.findall(r'"([a-z0-9_]+)"', block.group(1)))
    if "ppoll" not in names or len(names) < 4:
        sys.exit(f"tools/linux-gates.py: ALLOWED parsed as {sorted(names)}, which is not the syscall set")
    return names


def enumerations(text, allowed):
    """Parentheticals that list four or more ALLOWED names."""
    found = []
    for paren in re.findall(r"\(([^()]*)\)", text):
        names = []
        for name in re.findall(r"\b([a-z][a-z0-9_]*)\b", paren):
            if name in allowed and name not in names:
                names.append(name)
        if len(names) >= 4:
            found.append(names)
    return found


def problems(path, text, allowed):
    found = []
    for names in enumerations(text, allowed):
        missing = sorted(allowed - set(names))
        extra = ""
        if missing:
            extra = f" It omits {', '.join(missing)}."
        listed = ", ".join(names)
        found.append(f"{path}: enumerates the syscall allowlist ({listed}).{extra} {FIX}")
    return found


def main():
    allowed = allowed_names()
    if len(sys.argv) == 3 and sys.argv[1] == "--reject-file":
        found = problems(sys.argv[2], open(sys.argv[2], encoding="utf-8").read(), allowed)
        if not found:
            sys.exit(f"{sys.argv[2]}: expected a copied allowlist, found none")
        print("\n".join(found))
        sys.exit(1)
    if len(sys.argv) != 1:
        sys.exit("usage: tools/test-allowlist.py [--reject-file PATH]")

    found = []
    for rel in DOCS:
        found.extend(problems(rel, open(os.path.join(ROOT, rel), encoding="utf-8").read(), allowed))
    past = problems("6780476 PLAN.md", PAST_PLAN, allowed)
    if not past or not any("ppoll" in line for line in past):
        found.append("embedded 6780476 enumeration: the checker must reject it and name the missing ppoll")
    if found:
        print("\n".join(found))
        sys.exit(1)
    print(f"syscall allowlist has one source ({len(allowed)} names in ALLOWED); the 6780476 copy is rejected")


if __name__ == "__main__":
    main()
