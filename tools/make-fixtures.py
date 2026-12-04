"""Turn raw statusline stdin captures (fixtures/raw, not committed) into scrubbed fixtures.

Picks one capture per observed state and removes personal paths, ids and names.
Run from the project root:  python -I tools/make-fixtures.py
"""
import glob
import json
import os
import re

RAW = "fixtures/raw"
BS = chr(92)  # backslash, kept out of literals so shells cannot mangle it
UUID = re.compile(r"[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}")


def load(path):
    with open(path, encoding="utf-8") as fh:
        return json.load(fh)


def state(d):
    cw = d.get("context_window") or {}
    ws = d.get("workspace") or {}
    return (
        d["session_id"],
        "rate_limits" in d,
        cw.get("used_percentage") is None,
        "prompt_id" in d,
        "prompt_cache" in d,
        ws.get("git_worktree") is not None,
        d["cwd"] != ws.get("project_dir"),
    )


def name_for(s, order):
    _sid, rl, ctx_null, prompt, cache, wt, subdir = s
    parts = ["worktree" if wt else "plain"]
    parts.append("rl" if rl else "no-rl")
    parts.append("ctx-null" if ctx_null else "ctx")
    if prompt:
        parts.append("prompted")
    if cache:
        parts.append("cache")
    if subdir:
        parts.append("subdir")
    return f"{order:02d}-" + "-".join(parts)


def scrub(o, names=()):
    """Replace personal paths, ids and names. `names` are literal strings to replace with wt-1."""
    if isinstance(o, dict):
        return {k: scrub(v, names) for k, v in o.items()}
    if isinstance(o, list):
        return [scrub(v, names) for v in o]
    if isinstance(o, str):
        for name in names:
            o = o.replace(name, "wt-1")
        home = os.path.expanduser("~")
        user = os.path.basename(home)
        o = o.replace(home, "C:" + BS + "Users" + BS + "user")
        o = o.replace(home.replace(BS, "/"), "C:/Users/user")
        o = o.replace("C--Users-" + user, "C--Users-user")
        o = re.sub(r"(?i)(C:[\\/]Dev[\\/])[^\\/]+", lambda m: m.group(1) + "repo", o)
        o = re.sub(r"C--Dev-.+?--claude", "C--Dev-repo--claude", o)
        # Worktree directory names and document folders can carry ticket ids or project names.
        o = re.sub(r"(worktrees[\\/-]+)[^\\/\"]+", lambda m: m.group(1) + "wt-1", o)
        o = re.sub(r"(?<=[\\/])[a-z]+docs$", "docs", o)
        o = UUID.sub("00000000-0000-4000-8000-000000000000", o)
        o = re.sub(r"\\s\\\d+\\scratchpad", lambda m: BS + "s" + BS + "0" + BS + "scratchpad", o)
    return o


def main():
    seen = {}
    for path in sorted(glob.glob(RAW + "/*.json")):
        try:
            d = load(path)
        except ValueError:
            print("unparseable:", path)
            continue
        seen.setdefault(state(d), path)
    for old in glob.glob("fixtures/*.json"):
        os.remove(old)
    for order, (s, path) in enumerate(seen.items(), 1):
        raw = load(path)
        # The worktree name appears as a value and inside several paths; replace it everywhere.
        worktree = (raw.get("workspace") or {}).get("git_worktree")
        d = scrub(raw, (worktree,) if worktree else ())
        if "session_name" in d:
            d["session_name"] = "Example session name"
        out = f"fixtures/{name_for(s, order)}.json"
        with open(out, "w", encoding="utf-8", newline="\n") as fh:
            fh.write(json.dumps(d, separators=(",", ":"), ensure_ascii=False) + "\n")
        print(out, "<-", os.path.basename(path))


if __name__ == "__main__":
    main()
