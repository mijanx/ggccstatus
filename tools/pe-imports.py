"""List the DLLs and functions a PE executable imports, and optionally gate on them.

Usage: python -I tools/pe-imports.py <exe> [--allow dll,dll] [--require dll,dll] [--no-process]

With --allow, exits 1 if any imported DLL is not in the list. With --require, exits 1 if a listed
DLL is not imported (so an unparseable or import-less file cannot pass silently). It always exits 1
if the file has delay-load imports, imports anything by ordinal, or imports a function that loads
code at run time (LoadLibrary*, LoadPackagedLibrary, GetProcAddress, LdrLoadDll,
LdrGetProcedureAddress), because those bypass the list. With --no-process it also exits 1 if the
file imports a function that starts another program (CreateProcess*, WinExec, LoadModule,
ShellExecute*).
"""
import struct
import sys

DYNAMIC_LOADERS = ("loadlibrary", "loadpackagedlibrary", "getprocaddress", "ldrloaddll", "ldrgetprocedureaddress")
PROCESS_STARTERS = ("createprocess", "winexec", "loadmodule", "shellexecute", "ntcreateuserprocess", "rtlcreateuserprocess")


def parse(path):
    data = open(path, "rb").read()
    pe = struct.unpack_from("<I", data, 0x3C)[0]
    if data[:2] != b"MZ" or data[pe:pe + 4] != b"PE\0\0":
        raise ValueError("not a PE file")
    nsec = struct.unpack_from("<H", data, pe + 6)[0]
    optsize = struct.unpack_from("<H", data, pe + 20)[0]
    opt = pe + 24
    magic = struct.unpack_from("<H", data, opt)[0]
    if magic not in (0x10B, 0x20B):
        raise ValueError("unknown optional header magic")
    pe64 = magic == 0x20B
    ddir = opt + (112 if pe64 else 96)
    ndirs = struct.unpack_from("<I", data, ddir - 4)[0]

    def directory(index):
        if index >= ndirs:
            return 0, 0
        return struct.unpack_from("<II", data, ddir + 8 * index)

    secs = []
    for i in range(nsec):
        o = opt + optsize + 40 * i
        vsize, va, rsize, raw = struct.unpack_from("<IIII", data, o + 8)
        secs.append((va, max(vsize, rsize), raw))

    def off(rva):
        for va, size, raw in secs:
            if va <= rva < va + size:
                return rva - va + raw
        raise ValueError(f"RVA {rva:#x} is outside every section")

    def cstr(o):
        return data[o:data.index(b"\0", o)].decode("ascii", "replace")

    imports = {}
    imp_rva, _ = directory(1)
    if imp_rva:
        o = off(imp_rva)
        while True:
            oft, _, _, name, ft = struct.unpack_from("<IIIII", data, o)
            if not name:
                break
            funcs = []
            t = off(oft or ft)
            step, fmt, flag = (8, "<Q", 1 << 63) if pe64 else (4, "<I", 1 << 31)
            while True:
                v = struct.unpack_from(fmt, data, t)[0]
                if not v:
                    break
                funcs.append(f"#{v & 0xFFFF}" if v & flag else cstr(off(v) + 2))
                t += step
            imports.setdefault(cstr(off(name)).lower(), []).extend(funcs)
            o += 20
    delay_rva, delay_size = directory(13)
    return imports, bool(delay_rva and delay_size)


def option(name):
    if name not in sys.argv:
        return None
    if sys.argv.index(name) + 1 >= len(sys.argv):
        sys.exit(f"{name} needs a value")
    return {a.strip().lower() for a in sys.argv[sys.argv.index(name) + 1].split(",") if a.strip()}


def main():
    imports, has_delay = parse(sys.argv[1])
    for dll, funcs in sorted(imports.items()):
        print(f"{dll}: {', '.join(sorted(funcs))}")
    problems = []
    if has_delay:
        problems.append("delay-load import table present")
    for dll, funcs in imports.items():
        for f in funcs:
            if f.startswith("#"):
                problems.append(f"import by ordinal {dll}!{f}")
            elif f.lower().startswith(DYNAMIC_LOADERS):
                problems.append(f"run-time loader import {dll}!{f}")
            elif "--no-process" in sys.argv and f.lower().startswith(PROCESS_STARTERS):
                problems.append(f"process-starting import {dll}!{f}")
    allow = option("--allow")
    if allow is not None:
        for dll in sorted(set(imports) - allow):
            problems.append(f"forbidden import {dll}")
    require = option("--require")
    if require is not None:
        for dll in sorted(require - set(imports)):
            problems.append(f"expected import {dll} not found")
    if problems:
        print("FAILED: " + "; ".join(problems))
        sys.exit(1)


if __name__ == "__main__":
    main()
