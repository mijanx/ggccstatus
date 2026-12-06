"""Self-test of the source check in tools/linux-gates.py: the real src/ must pass, and every
mutation below, each a way the reviews found or tried to reach the operating system from
production code, must be caught. Runs on a copy of src/ in a temporary directory.

  python3 -I tools/test-source-gate.py
"""
import importlib.util
import os
import shutil
import sys
import tempfile

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
spec = importlib.util.spec_from_file_location("linux_gates", os.path.join(ROOT, "tools", "linux-gates.py"))
gates = importlib.util.module_from_spec(spec)
spec.loader.exec_module(gates)

MARKER = "const testing = std.testing;"
LINUX_DECL = "const linux = std.os.linux;\n"

# (file, where, text). where: "end" appends; "prod" inserts before the test marker (or appends if
# the file has none); "os" inserts after os.zig's `const linux` line; "after+use" appends the text
# after the marker and calls `Evil.go()` / `evilFn()` from production code.
MUTATIONS = [
    # Plain spellings.
    ("os.zig", "os", "fn m1() void { _ = linux.socket(2, 1, 0); }\n"),
    ("render.zig", "prod", "fn m2() void { _ = std.os.linux.socket(2, 1, 0); }\n"),
    ("render.zig", "prod", "fn m3() void { _ = std.posix.socket; }\n"),
    ("render.zig", "prod", "fn m4() void { _ = std.Io.net; }\n"),
    ("render.zig", "prod", "fn m5() void { _ = std.fs.cwd(); }\n"),
    ("render.zig", "prod", "fn m6() void { _ = std.process.spawn; }\n"),
    ("render.zig", "prod", "fn m7() void { std.debug.print(\"x\", .{}); }\n"),
    ("render.zig", "prod", "fn m8() void { std.testing.failPrint(\"x\", .{}); }\n"),
    ("render.zig", "prod", "extern \"c\" fn socket(a: c_int) c_int;\n"),
    ("render.zig", "prod", "extern fn socket(a: c_int) c_int;\n"),
    ("render.zig", "prod", "fn m9() void { asm volatile (\"syscall\"); }\n"),
    ("render.zig", "prod", "const m10 = @cImport(@cInclude(\"sys/socket.h\"));\n"),
    ("os.zig", "os", "fn m11() void { _ = std.posix.socket; }\n"),
    ("os.zig", "os", "fn m12() void { _ = linux.IoUring.init(8, 0); }\n"),
    ("os.zig", "os", "const m13 = std.os.linux;\n"),
    # Aliases and indirection.
    ("render.zig", "prod", "const S = std;\n"),
    ("render.zig", "prod", "const m14 = (std);\n"),
    ("render.zig", "prod", "fn probe(comptime s: type) void { _ = s; }\nfn m15() void { probe(std); }\n"),
    ("render.zig", "prod", "fn stdType() type { return std; }\n"),
    ("render.zig", "prod", "const m16 = @import(\"std\").os;\n"),
    ("render.zig", "prod", "const nm = \"s\" ++ \"td\";\nconst m17 = @import(nm);\n"),
    ("render.zig", "prod", "const m18 = @import(\"sneaky\");\n"),
    ("os.zig", "os", "const l2 = linux;\n"),
    ("os.zig", "os", "const l3 = (linux);\n"),
    ("os.zig", "os", "const l4 = if (is_windows) linux else linux;\n"),
    ("os.zig", "os", "fn gen(comptime N: type) void { _ = N; }\nfn m19() void { gen(linux); }\n"),
    # Spelling tricks.
    ("render.zig", "prod", "fn m20() void { _ = std\n    .posix\n    .socket; }\n"),
    ("os.zig", "os", "fn m21() void { _ = linux\n    .socket(2, 1, 0); }\n"),
    ("render.zig", "prod", "fn m22() void { _ = std.@\"os\".@\"linux\"; }\n"),
    ("os.zig", "os", "fn m23() void { _ = linux.@\"socket\"(2, 1, 0); }\n"),
    ("os.zig", "os", "fn m24() void { _ = @field(linux, \"sock\" ++ \"et\"); }\n"),
    ("render.zig", "prod", "const q = '\"'; const u = \"//\"; fn m25() void { _ = std.os.linux.socket(2, 1, 0); }\n"),
    # Production code hidden behind the test marker.
    ("render.zig", "after+use", " const Evil = struct { fn go() void {} };\n"),
    ("render.zig", "after+use", "inline fn evilFn() void {}\n"),
    ("render.zig", "end", " pub fn evilPub() void {}\n"),
    ("os.zig", "end", "pub fn late() void { _ = linux.socket(2, 1, 0); }\n"),
    ("os.zig", "marker-top", ""),
]


def mutate(src_dir, fname, where, text):
    path = os.path.join(src_dir, fname)
    s = open(path, encoding="utf-8").read()
    if where == "end":
        s += "\n" + text
    elif where == "prod":
        s = s.replace(MARKER, text + "\n" + MARKER, 1) if MARKER in s else s + "\n" + text
    elif where == "os":
        assert LINUX_DECL in s
        s = s.replace(LINUX_DECL, LINUX_DECL + text, 1)
    elif where == "after+use":
        call = "Evil.go();" if "Evil" in text else "evilFn();"
        s = s.replace("pub fn render(", f"fn useIt() void {{ {call} }}\npub fn render(", 1) + "\n" + text
        assert "useIt" in s
    elif where == "marker-top":
        s = s.replace(MARKER + "\n", "", 1).replace('const std = @import("std");\n',
                                                     'const std = @import("std");\n' + MARKER + "\n", 1)
    with open(path, "w", encoding="utf-8") as fh:
        fh.write(s)


def main():
    failures = []
    clean = gates.source_gate()
    if clean:
        failures.append(f"the real src/ fails the source check: {clean}")
    for i, (fname, where, text) in enumerate(MUTATIONS):
        tmp = tempfile.mkdtemp(prefix="ggcc-srcgate-")
        try:
            shutil.copytree(os.path.join(ROOT, "src"), os.path.join(tmp, "src"))
            mutate(os.path.join(tmp, "src"), fname, where, text)
            gates.ROOT = tmp
            found = gates.source_gate()
        finally:
            gates.ROOT = ROOT
            shutil.rmtree(tmp, ignore_errors=True)
        label = f"#{i + 1} {fname} {where}: {text.strip()[:60]!r}"
        if found:
            print(f"caught {label}: {found[0]}")
        else:
            failures.append(f"missed {label}")
            print(f"MISSED {label}")
    if failures:
        sys.exit(f"{len(failures)} problem(s):\n" + "\n".join(failures))
    print(f"source check: the real src/ passes and all {len(MUTATIONS)} mutations are caught")


if __name__ == "__main__":
    main()
