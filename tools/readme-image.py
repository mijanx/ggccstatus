"""Render the README's example status line to docs/statusline.svg.

  python3 -I tools/readme-image.py [--check] [path/to/ggccstatus binary]     (python on Windows)

--check writes nothing and exits 1 if docs/statusline.svg differs from what the binary draws now
(CI runs it, so the image cannot go stale).

Runs the real binary on a fixed payload with --color=true, then turns its ANSI output into
an SVG. Bars and pace arrows are drawn as shapes and every text run is stretched to its exact
column width, so the image looks the same whatever monospace font the viewer has.

The countdowns come from the current clock, so each reset time is set 20 seconds beyond the
figure shown, which keeps the figures fixed for that long. The cwd is given already shortened
(`~\\source\\ggccstatus`, shown as received because it matches no home directory), so every host
draws the same image. The output is checked against one expected line before anything is written.
"""
import json
import os
import platform
import re
import subprocess
import sys
import time
from html import escape

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
ARCH = "aarch64" if platform.machine().lower() in ("arm64", "aarch64") else "x86_64"
ARGS = [a for a in sys.argv[1:] if a != "--check"]
CHECK = "--check" in sys.argv[1:]
EXE = ARGS[0] if ARGS else os.path.join(
    ROOT, "zig-out", "bin", f"ggccstatus-{ARCH}-windows.exe" if os.name == "nt" else f"ggccstatus-{ARCH}-linux")
# Every segment but the Claude Code version, which would date the image.
SEGMENTS = "--segments=ctx+5h+7d+model+effort+profile+cwd+branch+lines+elapsed"
OUT = os.path.join(ROOT, "docs", "statusline.svg")
EXPECTED = (
    "ctx ███▏░░░░ 39%  "
    "5h █████░░░ 62% ▲+14% 2h36m  "
    "7d ███▎░░░░ 41% ▼-15% 3d2h  "
    "Fable 5.2 medium  ~\\source\\ggccstatus  main +321 -50  54m"
)

CW, LH, FS, PAD = 8.4, 22, 14, 14          # cell width, line height, font size, padding (px)
BG, FG, DIM = "#1e2127", "#d7dae0", "#808080"
BLOCKS = {"█": 8, "▉": 7, "▊": 6, "▋": 5, "▌": 4, "▍": 3, "▎": 2, "▏": 1}
LIGHT, UP, DOWN = "░", "▲", "▼"


def payload():
    now = int(time.time())
    return {
        "cwd": "~\\source\\ggccstatus",
        "version": "2.1.336",
        "model": {"id": "claude-fable-5-2", "display_name": "Fable 5.2"},
        "effort": {"level": "medium"},
        "worktree": {"branch": "main"},
        "cost": {"total_lines_added": 321, "total_lines_removed": 50, "total_duration_ms": 3293507},
        "context_window": {"used_percentage": 39},
        # 62% used, 2h36m left of 5h (48% elapsed): +14. 41% used, 3d2h left of 7d (56%): -15.
        "rate_limits": {
            "five_hour": {"used_percentage": 62, "resets_at": now + 9360 + 20},
            "seven_day": {"used_percentage": 41, "resets_at": now + 266400 + 20},
        },
    }


def render():
    if not os.path.isfile(EXE):
        sys.exit(f"{EXE} not found: build first (bash tools/build.sh) or pass the binary's path")
    env = {**os.environ, "COLUMNS": "200"}
    # Anything that would change the line on this host: colour opt-out, a Claude profile, git overrides.
    for k in ("NO_COLOR", "CLAUDE_CONFIG_DIR", "GIT_DIR", "GIT_CEILING_DIRECTORIES"):
        env.pop(k, None)
    try:
        r = subprocess.run([EXE, "--color=true", "--no-git", SEGMENTS], input=json.dumps(payload()).encode(),
                           capture_output=True, env=env, check=True, timeout=30)
    except subprocess.CalledProcessError as e:
        sys.exit(f"{EXE} exited {e.returncode}: {e.stderr.decode(errors='replace')}")
    except subprocess.TimeoutExpired:
        sys.exit(f"{EXE} did not finish in 30 s")
    return r.stdout.decode("utf-8").rstrip("\n")


def cells(line):
    """[(char, colour, bold)] per display column, from the program's SGR output. One code point is
    one column, which holds for EXPECTED (ASCII plus single-width block and arrow glyphs)."""
    colour, bold, res = FG, False, []
    for tok in re.split(r"(\x1b\[[0-9;]*m)", line):
        m = re.fullmatch(r"\x1b\[([0-9;]*)m", tok)
        if m:
            p = m.group(1)
            if p in ("", "0"):
                colour, bold = FG, False
            elif p == "1":
                bold = True
            elif p == "2":
                colour = DIM
            elif re.fullmatch(r"38;2;\d+;\d+;\d+", p):
                r, g, b = map(int, p.split(";")[2:5])
                colour = f"#{r:02x}{g:02x}{b:02x}"
            else:
                sys.exit(f"unhandled SGR code {p!r}: extend cells()")
            continue
        res += [(ch, colour, bold) for ch in tok]
    return res


def svg(cs):
    w = PAD * 2 + CW * len(cs)
    h = PAD * 2 + LH
    base = PAD + LH * 0.72
    parts = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{w:.0f}" height="{h:.0f}" viewBox="0 0 {w:.1f} {h}">',
             f'<rect width="100%" height="100%" rx="8" fill="{BG}"/>',
             f'<g font-family="ui-monospace,SFMono-Regular,Menlo,Consolas,\'Liberation Mono\',monospace" font-size="{FS}">']
    top, bh = PAD + 4, LH - 8
    special = set(BLOCKS) | {LIGHT, UP, DOWN, " "}
    i = 0
    while i < len(cs):
        ch, col, bold = cs[i]
        x = PAD + CW * i
        if ch in BLOCKS:
            # One rect per run of filled cells, so no seams show between cells.
            j, eighths = i, 0
            while j < len(cs) and cs[j][0] in BLOCKS and cs[j][1] == col:
                eighths += BLOCKS[cs[j][0]]
                j += 1
            parts.append(f'<rect x="{x:.1f}" y="{top}" width="{CW * eighths / 8:.2f}" height="{bh}" fill="{col}"/>')
            i = j
        elif ch == LIGHT:
            j = i
            while j < len(cs) and cs[j][0] == LIGHT and cs[j][1] == col:
                j += 1
            parts.append(f'<rect x="{x:.1f}" y="{top}" width="{CW * (j - i):.1f}" height="{bh}" fill="{col}" opacity="0.3"/>')
            i = j
        elif ch in (UP, DOWN):
            l, r, m = x + 0.8, x + CW - 0.8, x + CW / 2
            t, b = top + 3, top + bh - 3
            pts = f"{l:.1f},{b} {r:.1f},{b} {m:.1f},{t}" if ch == UP else f"{l:.1f},{t} {r:.1f},{t} {m:.1f},{b}"
            parts.append(f'<polygon points="{pts}" fill="{col}"/>')
            i += 1
        elif ch == " ":
            i += 1
        else:
            j = i
            while j < len(cs) and cs[j][1:] == (col, bold) and cs[j][0] not in special:
                j += 1
            text = "".join(c for c, _, _ in cs[i:j])
            weight = ' font-weight="bold"' if bold else ""
            parts.append(f'<text x="{x:.1f}" y="{base:.1f}" fill="{col}"{weight} textLength="{CW * (j - i):.1f}" '
                         f'lengthAdjust="spacingAndGlyphs" xml:space="preserve">{escape(text)}</text>')
            i = j
    parts.append("</g></svg>\n")
    return "\n".join(parts)


def show(s):
    return s.encode("ascii", "backslashreplace").decode()


def main():
    line = render()
    plain = re.sub(r"\x1b\[[0-9;]*m", "", line)
    if plain != EXPECTED:
        sys.exit(f"unexpected output, nothing written:\n  got  {show(plain)}\n  want {show(EXPECTED)}")
    image = svg(cells(line))
    rel = os.path.relpath(OUT, ROOT)
    if CHECK:
        with open(OUT, encoding="utf-8", newline="") as f:
            if f.read() != image:
                sys.exit(f"{rel} is stale: run python3 -I tools/readme-image.py and commit it")
        print(rel, "is current")
        return
    with open(OUT, "w", encoding="utf-8", newline="\n") as f:
        f.write(image)
    print("wrote", rel, f"({len(plain)} columns)")


if __name__ == "__main__":
    main()
