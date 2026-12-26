"""Would cross_check.c notice a mistake in the assembly? Puts each of these into a copy and runs the comparison on it.
Usage, after build.sh: python3 -I mistakes.py. They are all in the reading of JSON and the making of the line, which is what cross_check.c compares."""
import os
import subprocess
import sys
import tempfile
from concurrent.futures import ThreadPoolExecutor

HERE = os.path.dirname(os.path.abspath(__file__))
BUILD = os.path.join(HERE, "build")
MISTAKES = [  # what is wrong, the right text, the wrong text
    ("objects 17 deep are allowed", "    cmp edx, 16\n    jbe 2b", "    cmp edx, 17\n    jbe 2b"),
    ("a rounding bit of numbers above 2^63 is lost", "    or rax, rcx\n    cvtsi2sd", "    cvtsi2sd"),
    ("a reset at time 0 is shown", "    jbe missing", "    jb missing"),
    ("a wide symbol counts as narrow", "range 0x2B50, 0x2B50, 2; ", ""),
    ("a wrong surrogate is accepted", "    cmp ecx, 0x400\n    jae 3f", "    cmp ecx, 0x3FF\n    jae 3f"),
    ("a full string goes on", "    inc r10d\n    jmp 2b\n81:", "    jmp 2b\n81:"),
    ("the pace turns yellow too late", "    cmp edx, 5\n    jge 2f", "    cmp edx, 6\n    jge 2f"),
    ("a second marker is missing", "    cmp dword ptr [v_most], 11", "    cmp dword ptr [v_most], 12"),
    ("16 bytes are read past the end", "1:  lea rax, [rsi + 16]         // 16 bytes at a time\n    cmp rax, rdi\n    ja 2f",
     "1:  lea rax, [rsi + 16]\n    cmp rsi, rdi\n    ja 2f"),
    ("20 digits are read", "    cmp r8d, 19\n    jae 4f", "    cmp r8d, 20\n    jae 4f"),
    ("the home folder matches half a name", "    cmp byte ptr [rbx + rax], '/'\n    jne 6f\n", ""),
    ("over-long UTF-8 is accepted", "    cmp eax, 0x800\n    jb 8f\n    lea r10d", "    lea r10d"),
    ("only the last byte of a key's length is compared", "    movzx r9d, byte ptr [r10 + 18]\n    cmp rcx, r9\n", "    cmp cl, [r10 + 18]\n"),
]


def main():
    with open(os.path.join(HERE, "statusline.S"), encoding="utf-8") as file:
        source = file.read()
    objects = [os.path.join(BUILD, f"check-{name}.o") for name in ("main", "c", "cpp")]
    zig = os.path.join(HERE, "../../zig-out/helpers/line.a")
    with tempfile.TemporaryDirectory(prefix="ggcc-mistakes-") as folder:

        def noticed(index):
            what, right, wrong = MISTAKES[index]
            assert source.count(right) == 1, f"{what}: the text is in the source {source.count(right)} times"
            path = os.path.join(folder, str(index))
            with open(path + ".S", "w", encoding="utf-8") as file:
                file.write(source.replace(right, wrong))
            subprocess.run(["gcc", "-c", "-x", "assembler-with-cpp", "-I", HERE, "-DLIBRARY", path + ".S", "-o", path + ".o"], check=True)
            subprocess.run(["g++", "-no-pie", *objects, path + ".o", zig, "-lm", "-o", path], check=True)
            for arguments in ("random 5 150000", "codepoints 0x2000 0x3000"):
                status = subprocess.run([path, *arguments.split()], capture_output=True, timeout=300).returncode
                if status:
                    return f"noticed by {arguments}, " + (f"signal {-status}" if status < 0 else "a different line")
            return "NOT noticed"

        with ThreadPoolExecutor(6) as pool:
            results = list(pool.map(noticed, range(len(MISTAKES))))
    for (what, _, _), result in zip(MISTAKES, results):
        print(f"{what:50} {result}")
    missed = [what for (what, _, _), result in zip(MISTAKES, results) if result.startswith("NOT")]
    sys.exit(missed != [MISTAKES[1][0]])  # that one can't change a line


if __name__ == "__main__":
    main()
