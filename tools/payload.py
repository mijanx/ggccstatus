"""Write a benchmark or gate payload: fixture 01 with its working directory set to a directory
that exists on this machine, so that the git reader really runs (the captured fixtures have a
Windows working directory). One generator for CI, tools/bench-linux.sh and tools/linux-gates.py.

  python3 -I tools/payload.py <working directory> <output file>
"""
import json
import os
import sys

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))


def payload_for(cwd):
    with open(os.path.join(ROOT, "fixtures", "01-plain-rl-ctx-prompted-cache.json"), encoding="utf-8") as fh:
        d = json.load(fh)
    d["cwd"] = d["workspace"]["current_dir"] = cwd
    return (json.dumps(d, separators=(",", ":")) + "\n").encode("utf-8")


if __name__ == "__main__":
    if len(sys.argv) != 3:
        sys.exit(__doc__)
    with open(sys.argv[2], "wb") as fh:
        fh.write(payload_for(os.path.abspath(sys.argv[1])))
