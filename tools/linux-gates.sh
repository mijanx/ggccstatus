#!/bin/bash
# Linux gates for a built ggccstatus binary (PLAN.md section 4, rules 1 and 2). Used by CI and by
# the release workflow, so that what is published has passed the same checks.
#
#   tools/linux-gates.sh <binary> <output directory>
#
# 1. The binary is statically linked.
# 2. One render, with its working directory inside a real git repository so that the git reader
#    runs, makes no system call outside a short allowlist: no network, no second process.
# Writes the payload, the full trace and the per-call counts into the output directory.
set -euo pipefail
bin="$1"
out="$2"
branch="ggcc-e2e-branch"
allowed='execve prlimit64 ioctl read write statx openat close clock_gettime geteuid exit_group'

mkdir -p "$out" e2e-repo/.git
printf 'ref: refs/heads/%s\n' "$branch" > e2e-repo/.git/HEAD
python3 -I - "$out/gates-in-repo.json" <<'PY'
import json, os, sys
d = json.load(open("fixtures/01-plain-rl-ctx-prompted-cache.json", encoding="utf-8"))
d["cwd"] = d["workspace"]["current_dir"] = os.path.abspath("e2e-repo")
with open(sys.argv[1], "w", encoding="utf-8", newline="\n") as fh:
    fh.write(json.dumps(d, separators=(",", ":")) + "\n")
PY

file "$bin"
deps="$(ldd "$bin" 2>&1 || true)"
case "$deps" in *'=>'*) echo "$bin is dynamically linked: $deps"; exit 1 ;; esac

if ! command -v strace >/dev/null; then sudo apt-get update -q && sudo apt-get install -y -q strace; fi
NO_COLOR=1 COLUMNS=200 strace -f -o "$out/strace-full.txt" "$bin" < "$out/gates-in-repo.json" | tee "$out/line.txt"
cat "$out/strace-full.txt"
grep -qE "(^| )$branch( |\$)" "$out/line.txt" || { echo "the branch was not read, so the trace does not cover the git reader"; exit 1; }

# strace prefixes each line with a pid only when it follows more than one process.
sed -nE 's/^([0-9]+ +)?([a-z_0-9]+)\(.*/\2/p' "$out/strace-full.txt" | sort | uniq -c | tee "$out/syscalls.txt"
bad=""
for name in $(awk '{print $2}' "$out/syscalls.txt"); do
  case " $allowed " in *" $name "*) ;; *) bad="$bad $name" ;; esac
done
if [ -n "$bad" ]; then echo "system calls outside the allowlist:$bad"; exit 1; fi
# The one ioctl allowed is the console check on stdin, which fails here because stdin is a file.
other_ioctl="$(grep -E '^([0-9]+ +)?ioctl\(' "$out/strace-full.txt" | grep -vE 'ioctl\(0, TCGETS, .*\) += -1 ENOTTY' || true)"
if [ -n "$other_ioctl" ]; then echo "unexpected ioctl: $other_ioctl"; exit 1; fi
if [ "$(awk '$2 == "execve" {print $1}' "$out/syscalls.txt")" != "1" ]; then echo "expected exactly one execve"; exit 1; fi
grep -qE '^([0-9]+ +)?write\(1, ' "$out/strace-full.txt" || { echo "the trace shows no write to stdout"; exit 1; }
echo "linux gates passed for $bin"
