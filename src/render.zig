//! Renders the status line from scanned input (PLAN.md 6.3, 6.4, 6.6).
//! Pure: everything that varies (clock, width, environment, branch) arrives through `Env`.
const std = @import("std");
const scan = @import("scan.zig");

pub const Input = scan.Input;

pub const ColorMode = enum { auto, c16, c256, truecolor, none };

pub const Seg = enum(u4) { ctx, five, week, model, effort, profile, cwd, branch, lines, elapsed, version };
pub const seg_names = [_][]const u8{ "ctx", "5h", "7d", "model", "effort", "profile", "cwd", "branch", "lines", "elapsed", "version" };
pub const all_segments: u16 = (1 << seg_names.len) - 1;

comptime {
    // `seg_names[i]` is the flag spelling of the Seg whose value is i; keep the two in step.
    std.debug.assert(@intFromEnum(Seg.version) + 1 == seg_names.len); // version is the last Seg
}

pub const Options = struct {
    lines: u8 = 1,
    color: ColorMode = .auto,
    segments: u16 = all_segments,
    bar: u8 = 8,
    ascii: bool = false,
    padding: u8 = 0,
    no_git: bool = false,
    /// An unknown flag or invalid value was seen; shown as a `!flag` marker.
    bad_flag: bool = false,

    fn has(self: Options, s: Seg) bool {
        return self.segments & (@as(u16, 1) << @intFromEnum(s)) != 0;
    }
};

pub const Env = struct {
    /// Unix seconds.
    now: i64,
    columns: ?u32 = null,
    no_color: bool = false,
    /// Home directory, for the `~` prefix. Empty if unknown.
    home: []const u8 = "",
    /// Value of CLAUDE_CONFIG_DIR. Empty if unset.
    config_dir: []const u8 = "",
    /// Branch name already resolved by the caller (stdin `worktree.branch` or the git reader). Empty if none.
    branch: []const u8 = "",
    /// Windows path rules: both separators, case-insensitive home match.
    windows: bool,
};

pub const out_cap = 4096;
const five_hour_secs: i64 = 18_000;
const seven_day_secs: i64 = 604_800;
/// Truncation steps, applied cumulatively until the line fits (PLAN.md 6.6):
///  1 drop version      2 drop elapsed     3 drop lines        4 drop effort
///  5 cwd to last part  6 drop profile     7 branch to 16 cols 8 bars to 4 cells
///  9 drop pace        10 drop countdowns 11 drop cwd         12 drop branch
/// 13 drop model       14 drop bars       15 one-space gaps   16 drop the ctx/5h/7d labels
const max_level = 16;

const Style = enum { dim, green, yellow, red, bold, blue, cyan };

const Buf = struct {
    buf: []u8,
    len: usize = 0,
    overflow: bool = false,
    /// Separator between segments: two spaces, or one from truncation step 15.
    gap: []const u8 = "  ",

    fn put(self: *Buf, bytes: []const u8) void {
        if (bytes.len > self.buf.len - self.len) {
            self.overflow = true;
            return;
        }
        @memcpy(self.buf[self.len..][0..bytes.len], bytes);
        self.len += bytes.len;
    }

    fn putInt(self: *Buf, v: u64) void {
        var tmp: [20]u8 = undefined;
        var i: usize = tmp.len;
        var x = v;
        while (true) {
            i -= 1;
            tmp[i] = @intCast('0' + x % 10);
            x /= 10;
            if (x == 0) break;
        }
        self.put(tmp[i..]);
    }

    fn slice(self: *const Buf) []const u8 {
        return self.buf[0..self.len];
    }
};

const Ctx = struct {
    in: *const Input,
    opt: Options,
    env: Env,
    color: ColorMode,

    fn on(self: *const Ctx, w: *Buf, style: Style) void {
        const seq: []const u8 = switch (self.color) {
            .none, .auto => return,
            .c16 => switch (style) {
                .dim => "\x1b[2m",
                .green => "\x1b[32m",
                .yellow => "\x1b[33m",
                .red => "\x1b[31m",
                .bold => "\x1b[1m",
                .blue => "\x1b[34m",
                .cyan => "\x1b[36m",
            },
            .c256 => switch (style) {
                .dim => "\x1b[38;5;245m",
                .green => "\x1b[38;5;78m",
                .yellow => "\x1b[38;5;179m",
                .red => "\x1b[38;5;203m",
                .bold => "\x1b[1m",
                .blue => "\x1b[38;5;75m",
                .cyan => "\x1b[38;5;80m",
            },
            .truecolor => switch (style) {
                .dim => "\x1b[38;2;128;128;128m",
                .green => "\x1b[38;2;87;199;133m",
                .yellow => "\x1b[38;2;229;192;123m",
                .red => "\x1b[38;2;240;113;120m",
                .bold => "\x1b[1m",
                .blue => "\x1b[38;2;97;175;239m",
                .cyan => "\x1b[38;2;86;182;194m",
            },
        };
        w.put(seq);
    }

    fn off(self: *const Ctx, w: *Buf) void {
        switch (self.color) {
            .none, .auto => {},
            else => w.put("\x1b[0m"),
        }
    }

    fn styled(self: *const Ctx, w: *Buf, style: Style, text: []const u8) void {
        self.on(w, style);
        w.put(text);
        self.off(w);
    }
};

// ---- text handling ---------------------------------------------------------------------------

const Decoded = struct { cp: u21, len: usize };

/// Decode one code point; invalid or truncated sequences yield U+FFFD and consume one byte.
fn decode(s: []const u8) Decoded {
    const b0 = s[0];
    if (b0 < 0x80) return .{ .cp = b0, .len = 1 };
    var need: usize = 0;
    var cp: u21 = 0;
    var min: u21 = 0;
    if (b0 & 0xE0 == 0xC0) {
        need = 1;
        cp = b0 & 0x1F;
        min = 0x80;
    } else if (b0 & 0xF0 == 0xE0) {
        need = 2;
        cp = b0 & 0x0F;
        min = 0x800;
    } else if (b0 & 0xF8 == 0xF0) {
        need = 3;
        cp = b0 & 0x07;
        min = 0x10000;
    } else return .{ .cp = 0xFFFD, .len = 1 };
    if (s.len < need + 1) return .{ .cp = 0xFFFD, .len = 1 };
    for (s[1 .. need + 1]) |b| {
        if (b & 0xC0 != 0x80) return .{ .cp = 0xFFFD, .len = 1 };
        cp = (cp << 6) | (b & 0x3F);
    }
    if (cp < min or cp > 0x10FFFF or (cp >= 0xD800 and cp <= 0xDFFF)) return .{ .cp = 0xFFFD, .len = 1 };
    return .{ .cp = cp, .len = need + 1 };
}

/// Characters never echoed to the terminal: C0, DEL, C1, bidi and other invisible format controls.
pub fn isUnsafe(cp: u21) bool {
    return cp < 0x20 or (cp >= 0x7F and cp <= 0x9F) or
        (cp >= 0x200B and cp <= 0x200F) or (cp >= 0x202A and cp <= 0x202E) or
        (cp >= 0x2060 and cp <= 0x206F) or cp == 0xFEFF or cp == 0x061C or cp == 0x2028 or cp == 0x2029 or
        (cp >= 0xFFF9 and cp <= 0xFFFB) or (cp >= 0xE0000 and cp <= 0xE007F) or
        cp == 0x00AD or cp == 0x034F or cp == 0x180E or cp == 0x115F or cp == 0x1160 or
        cp == 0x3164 or cp == 0xFFA0;
}

fn cpWidth(cp: u21) usize {
    if ((cp >= 0x0300 and cp <= 0x036F) or (cp >= 0xFE00 and cp <= 0xFE0F) or
        (cp >= 0x1AB0 and cp <= 0x1AFF) or (cp >= 0x20D0 and cp <= 0x20FF)) return 0;
    if ((cp >= 0x1100 and cp <= 0x115F) or (cp >= 0x2E80 and cp <= 0xA4CF) or
        (cp >= 0xAC00 and cp <= 0xD7A3) or (cp >= 0xF900 and cp <= 0xFAFF) or
        (cp >= 0xFE30 and cp <= 0xFE4F) or (cp >= 0xFF00 and cp <= 0xFF60) or
        (cp >= 0xFFE0 and cp <= 0xFFE6) or (cp >= 0x1F300 and cp <= 0x1FAFF) or
        (cp >= 0x20000 and cp <= 0x3FFFD)) return 2;
    // Emoji outside the main blocks that terminals draw two columns wide.
    if (cp >= 0x231A and cp <= 0x2B55) {
        for (wide_symbols) |r| {
            if (cp >= r[0] and cp <= r[1]) return 2;
        }
    }
    return 1;
}

const wide_symbols = [_][2]u21{
    .{ 0x231A, 0x231B }, .{ 0x23E9, 0x23EC }, .{ 0x23F0, 0x23F0 }, .{ 0x23F3, 0x23F3 }, .{ 0x25FD, 0x25FE },
    .{ 0x2614, 0x2615 }, .{ 0x2648, 0x2653 }, .{ 0x267F, 0x267F }, .{ 0x2693, 0x2693 }, .{ 0x26A1, 0x26A1 },
    .{ 0x26AA, 0x26AB }, .{ 0x26BD, 0x26BE }, .{ 0x26C4, 0x26C5 }, .{ 0x26CE, 0x26CE }, .{ 0x26D4, 0x26D4 },
    .{ 0x26EA, 0x26EA }, .{ 0x26F2, 0x26F3 }, .{ 0x26F5, 0x26F5 }, .{ 0x26FA, 0x26FA }, .{ 0x26FD, 0x26FD },
    .{ 0x2705, 0x2705 }, .{ 0x270A, 0x270B }, .{ 0x2728, 0x2728 }, .{ 0x274C, 0x274C }, .{ 0x274E, 0x274E },
    .{ 0x2753, 0x2755 }, .{ 0x2757, 0x2757 }, .{ 0x2795, 0x2797 }, .{ 0x27B0, 0x27B0 }, .{ 0x27BF, 0x27BF },
    .{ 0x2B1B, 0x2B1C }, .{ 0x2B50, 0x2B50 }, .{ 0x2B55, 0x2B55 },
};

/// Display width of untrusted text after sanitising.
fn textWidth(s: []const u8) usize {
    var i: usize = 0;
    var w: usize = 0;
    while (i < s.len) {
        const d = decode(s[i..]);
        i += d.len;
        if (!isUnsafe(d.cp)) w += cpWidth(d.cp);
    }
    return w;
}

/// Append untrusted text: sanitised, valid UTF-8, at most `max_cols` columns (with an ellipsis if cut).
fn putText(c: *const Ctx, w: *Buf, s: []const u8, max_cols: usize) void {
    const ell: []const u8 = if (c.opt.ascii) ".." else "\u{2026}";
    const ell_w: usize = if (c.opt.ascii) 2 else 1;
    const fits = textWidth(s) <= max_cols;
    const limit = if (fits) max_cols else (if (max_cols > ell_w) max_cols - ell_w else 0);
    var i: usize = 0;
    var used: usize = 0;
    while (i < s.len) {
        const d = decode(s[i..]);
        i += d.len;
        if (isUnsafe(d.cp)) continue;
        const cw = cpWidth(d.cp);
        if (used + cw > limit) break;
        var enc: [4]u8 = undefined;
        const n = scan.encodeUtf8(d.cp, &enc);
        w.put(enc[0..n]);
        used += cw;
    }
    if (!fits) w.put(ell);
}

/// Display width of our own output: CSI sequences count zero.
pub fn displayWidth(s: []const u8) usize {
    var i: usize = 0;
    var w: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1B) {
            i += 1;
            if (i < s.len and s[i] == '[') {
                i += 1;
                while (i < s.len and !(s[i] >= 0x40 and s[i] <= 0x7E)) i += 1;
                if (i < s.len) i += 1;
            }
            continue;
        }
        const d = decode(s[i..]);
        i += d.len;
        w += cpWidth(d.cp);
    }
    return w;
}

/// Last resort when every truncation step has been applied and the line is still too wide:
/// cut at a column boundary, never inside a UTF-8 or escape sequence.
fn hardCut(s: []const u8, max_cols: usize) usize {
    var i: usize = 0;
    var w: usize = 0;
    while (i < s.len) {
        if (s[i] == 0x1B) {
            var j = i + 1;
            if (j < s.len and s[j] == '[') {
                j += 1;
                while (j < s.len and !(s[j] >= 0x40 and s[j] <= 0x7E)) j += 1;
                if (j < s.len) j += 1;
            }
            i = j;
            continue;
        }
        const d = decode(s[i..]);
        const cw = cpWidth(d.cp);
        if (w + cw > max_cols) return i;
        w += cw;
        i += d.len;
    }
    return i;
}

// ---- pieces ----------------------------------------------------------------------------------

fn pctStyle(p: u8) Style {
    return if (p < 50) .green else if (p < 80) .yellow else .red;
}

fn putBar(c: *const Ctx, w: *Buf, pct: ?u8, cells: usize) void {
    const p: usize = pct orelse 0;
    const eighths = (p * cells * 8 + 50) / 100;
    var full = eighths / 8;
    var part = eighths % 8;
    if (c.opt.ascii) {
        full = (eighths + 4) / 8;
        part = 0;
    }
    if (full > cells) full = cells;
    if (full > 0 or part > 0) {
        c.on(w, pctStyle(@intCast(p)));
        var i: usize = 0;
        while (i < full) : (i += 1) w.put(if (c.opt.ascii) "#" else "\u{2588}");
        if (part > 0) {
            const partials = [_][]const u8{ "\u{258F}", "\u{258E}", "\u{258D}", "\u{258C}", "\u{258B}", "\u{258A}", "\u{2589}" };
            w.put(partials[part - 1]);
        }
        c.off(w);
    }
    const drawn = full + @as(usize, if (part > 0) 1 else 0);
    if (drawn < cells) {
        c.on(w, .dim);
        var i: usize = drawn;
        while (i < cells) : (i += 1) w.put(if (c.opt.ascii) "-" else "\u{2591}");
        c.off(w);
    }
}

fn putDuration(w: *Buf, secs: u64) void {
    if (secs < 60) {
        w.put("<1m");
    } else if (secs < 3600) {
        w.putInt(secs / 60);
        w.put("m");
    } else if (secs < 86_400) {
        w.putInt(secs / 3600);
        w.put("h");
        w.putInt(secs % 3600 / 60);
        w.put("m");
    } else {
        w.putInt(secs / 86_400);
        w.put("d");
        w.putInt(secs % 86_400 / 3600);
        w.put("h");
    }
}

fn barCells(c: *const Ctx, level: u8) usize {
    if (level >= 14) return 0;
    const n: usize = c.opt.bar;
    return if (level >= 8 and n > 4) 4 else n;
}

fn sep(w: *Buf, first: *bool) void {
    if (!first.*) w.put(w.gap);
    first.* = false;
}

fn putPercent(c: *const Ctx, w: *Buf, pct: ?u8) void {
    if (pct) |p| {
        c.on(w, pctStyle(p));
        w.putInt(p);
        w.put("%");
        c.off(w);
    } else {
        c.styled(w, .dim, if (c.opt.ascii) "-" else "\u{2013}");
    }
}

fn segContext(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    if (!c.opt.has(.ctx)) return;
    sep(w, first);
    if (level < 16) {
        c.styled(w, .dim, "ctx");
        w.put(" ");
    }
    const cells = barCells(c, level);
    if (cells > 0) {
        putBar(c, w, c.in.ctx_pct, cells);
        w.put(" ");
    }
    putPercent(c, w, c.in.ctx_pct);
}

fn segUsage(c: *const Ctx, w: *Buf, first: *bool, level: u8, which: Seg, label: []const u8, pct_opt: ?u8, reset: ?i64, window: i64) void {
    if (!c.opt.has(which)) return;
    const pct = pct_opt orelse return;
    sep(w, first);
    if (level < 16) {
        c.styled(w, .dim, label);
        w.put(" ");
    }
    const cells = barCells(c, level);
    if (cells > 0) {
        putBar(c, w, pct, cells);
        w.put(" ");
    }
    putPercent(c, w, pct);

    const r = reset orelse return;
    const remaining = r - c.env.now;
    if (remaining <= 0 or remaining > window + 60) return;
    if (level < 9) {
        const rem_clamped = if (remaining > window) window else remaining;
        const elapsed_pct: i64 = @divTrunc((window - rem_clamped) * 100 + @divTrunc(window, 2), window);
        const pace: i64 = @as(i64, pct) - elapsed_pct;
        // Always shown: ▲+N% at or ahead of an even burn, ▼-N% behind it (headroom).
        w.put(" ");
        c.on(w, if (pace >= 20) .red else if (pace >= 5) .yellow else if (pace < 0) .green else .dim);
        if (pace >= 0) {
            w.put(if (c.opt.ascii) "^+" else "\u{25B2}+");
            w.putInt(@intCast(pace));
        } else {
            w.put(if (c.opt.ascii) "v-" else "\u{25BC}-");
            w.putInt(@intCast(-pace));
        }
        w.put("%");
        c.off(w);
    }
    if (level < 10) {
        w.put(" ");
        c.on(w, .dim);
        putDuration(w, @intCast(remaining));
        c.off(w);
    }
}

fn segModel(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    if (!c.opt.has(.model) or level >= 13) return;
    const name = if (c.in.model_name.has()) c.in.model_name.slice() else if (c.in.model_id.has()) c.in.model_id.slice() else return;
    if (textWidth(name) == 0) return;
    sep(w, first);
    c.on(w, .bold);
    putText(c, w, name, 32);
    c.off(w);
    if (c.opt.has(.effort) and level < 4 and c.in.effort.has() and textWidth(c.in.effort.slice()) > 0) {
        w.put(" ");
        c.on(w, .dim);
        putText(c, w, c.in.effort.slice(), 8);
        c.off(w);
    }
}

fn isSep(c: *const Ctx, b: u8) bool {
    return b == '/' or (c.env.windows and b == '\\');
}

fn trimTrailingSeps(c: *const Ctx, p: []const u8) []const u8 {
    var end = p.len;
    while (end > 1 and isSep(c, p[end - 1])) end -= 1;
    return p[0..end];
}

fn lowerAscii(b: u8) u8 {
    return if (b >= 'A' and b <= 'Z') b + 32 else b;
}

/// Length of the home prefix in `path` if `path` is the home directory or lies inside it.
fn homePrefix(c: *const Ctx, path: []const u8) ?usize {
    const home = trimTrailingSeps(c, c.env.home);
    if (home.len == 0 or path.len < home.len) return null;
    for (home, path[0..home.len]) |h, p| {
        if (h == p) continue;
        if (c.env.windows and ((isSep(c, h) and isSep(c, p)) or lowerAscii(h) == lowerAscii(p))) continue;
        return null;
    }
    if (path.len > home.len and !isSep(c, path[home.len])) return null;
    return home.len;
}

/// Start index of the last `n` components of `path` (0 if it has fewer).
fn lastComponents(c: *const Ctx, path: []const u8, n: usize) usize {
    var i = path.len;
    var seen: usize = 0;
    while (i > 0) {
        i -= 1;
        if (isSep(c, path[i])) {
            seen += 1;
            if (seen == n) return i + 1;
        }
    }
    return 0;
}

fn profileName(c: *const Ctx) []const u8 {
    const dir = trimTrailingSeps(c, c.env.config_dir);
    if (dir.len == 0) return "";
    const base = dir[lastComponents(c, dir, 1)..];
    if (std.mem.eql(u8, base, ".claude")) return "";
    const prefix = ".claude-";
    if (base.len > prefix.len and std.mem.eql(u8, base[0..prefix.len], prefix)) return base[prefix.len..];
    return base;
}

fn segProfile(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    if (!c.opt.has(.profile) or level >= 6) return;
    const name = profileName(c);
    if (textWidth(name) == 0) return;
    sep(w, first);
    c.on(w, .dim);
    w.put("[");
    putText(c, w, name, 24);
    w.put("]");
    c.off(w);
}

fn segCwd(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    if (!c.opt.has(.cwd) or level >= 11) return;
    const raw = if (c.in.cwd.has()) c.in.cwd.slice() else if (c.in.ws_dir.has()) c.in.ws_dir.slice() else return;
    const path = trimTrailingSeps(c, raw);
    if (textWidth(path) == 0) return;
    const ell: []const u8 = if (c.opt.ascii) ".." else "\u{2026}";
    sep(w, first);
    c.on(w, .blue);
    const home_len = homePrefix(c, path);
    if (level >= 5) {
        if (home_len != null and home_len.? == path.len) {
            w.put("~");
        } else {
            // A filesystem root has no last component; show it as it is.
            const last = path[lastComponents(c, path, 1)..];
            putText(c, w, if (textWidth(last) > 0) last else path, 40);
        }
    } else {
        const rest = if (home_len) |h| path[h..] else path;
        const tilde: usize = if (home_len != null) 1 else 0;
        if (tilde + textWidth(rest) <= 40) {
            if (home_len != null) w.put("~");
            putText(c, w, rest, 40);
        } else {
            const start = lastComponents(c, path, 2);
            if (start > 0) {
                w.put(ell);
                putText(c, w, path[start - 1 ..], 64);
            } else {
                putText(c, w, path, 40);
            }
        }
    }
    c.off(w);
}

fn hasLines(c: *const Ctx) bool {
    if (!c.opt.has(.lines)) return false;
    // Shown only when the added count is known (PLAN.md 6.1); a missing removed count is 0.
    const added = c.in.lines_added orelse return false;
    return added != 0 or (c.in.lines_removed orelse 0) != 0;
}

fn segBranchAndLines(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    var branch_shown = false;
    // No working directory on stdin means no branch either (PLAN.md 6.1).
    const have_cwd = c.in.cwd.has() or c.in.ws_dir.has();
    if (c.opt.has(.branch) and have_cwd and level < 12 and textWidth(c.env.branch) > 0) {
        sep(w, first);
        c.on(w, .cyan);
        putText(c, w, c.env.branch, if (level >= 7) 16 else 48);
        c.off(w);
        branch_shown = true;
    }
    if (level < 3 and hasLines(c)) {
        if (branch_shown) w.put(" ") else sep(w, first);
        c.on(w, .green);
        w.put("+");
        w.putInt(c.in.lines_added orelse 0);
        c.off(w);
        w.put(" ");
        c.on(w, .red);
        w.put("-");
        w.putInt(c.in.lines_removed orelse 0);
        c.off(w);
    }
}

fn segElapsed(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    if (!c.opt.has(.elapsed) or level >= 2) return;
    const ms = c.in.duration_ms orelse return;
    sep(w, first);
    c.on(w, .dim);
    putDuration(w, ms / 1000);
    c.off(w);
}

fn segVersion(c: *const Ctx, w: *Buf, first: *bool, level: u8) void {
    if (!c.opt.has(.version) or level >= 1) return;
    if (!c.in.version.has() or textWidth(c.in.version.slice()) == 0) return;
    sep(w, first);
    c.on(w, .dim);
    w.put("v");
    putText(c, w, c.in.version.slice(), 16);
    c.off(w);
}

const Part = enum { all, usage, info };

fn buildLine(c: *const Ctx, w: *Buf, part: Part, level: u8) void {
    var first = true;
    if (part != .info) {
        segContext(c, w, &first, level);
        segUsage(c, w, &first, level, .five, "5h", c.in.five_pct, c.in.five_reset, five_hour_secs);
        segUsage(c, w, &first, level, .week, "7d", c.in.week_pct, c.in.week_reset, seven_day_secs);
    }
    if (part != .usage) {
        segModel(c, w, &first, level);
        segProfile(c, w, &first, level);
        segCwd(c, w, &first, level);
        segBranchAndLines(c, w, &first, level);
        segElapsed(c, w, &first, level);
        segVersion(c, w, &first, level);
    }
}

/// Columns the error markers need, including the separator before each.
fn markerWidth(c: *const Ctx, gap: usize) usize {
    var n: usize = 0;
    if (c.in.malformed) n += gap + 5;
    if (c.opt.bad_flag) n += gap + 5;
    return n;
}

fn putMarkers(c: *const Ctx, w: *Buf, line_start: usize) void {
    // "Empty" means nothing visible: a line cut down to bare colour codes still counts as empty.
    var first = displayWidth(w.buf[line_start..w.len]) == 0;
    if (c.in.malformed) {
        sep(w, &first);
        c.styled(w, .red, "!json");
    }
    if (c.opt.bad_flag) {
        sep(w, &first);
        c.styled(w, .red, "!flag");
    }
}

/// Build one output line at the first truncation level that fits `avail_total` columns.
/// Error markers are never truncated away: their width is set aside first and they are appended
/// after the rest of the line has been fitted.
fn fitLine(c: *const Ctx, out: *Buf, part: Part, avail_total: usize, markers: bool) void {
    const start = out.len;
    var avail: usize = 0;
    var level: u8 = 0;
    var fits = false;
    while (true) : (level += 1) {
        out.len = start;
        out.overflow = false;
        out.gap = if (level >= 15) " " else "  ";
        const reserved = if (markers) markerWidth(c, out.gap.len) else 0;
        avail = if (avail_total > reserved) avail_total - reserved else 0;
        buildLine(c, out, part, level);
        if (!out.overflow and displayWidth(out.buf[start..out.len]) <= avail) {
            fits = true;
            break;
        }
        if (level == max_level) break;
    }
    if (!fits) {
        // Nothing left to drop: cut hard and close any open colour.
        out.len = start + hardCut(out.buf[start..out.len], avail);
        out.overflow = false;
        if (colourOpen(out.buf[start..out.len])) c.off(out);
    }
    if (markers) {
        putMarkers(c, out, start);
        // Only possible when the markers alone are wider than the line: both of them at the
        // 10-column floor. They then stand alone, joined without a space, as on the fallback line.
        if (displayWidth(out.buf[start..out.len]) > avail_total) {
            out.len = start;
            if (c.in.malformed) c.styled(out, .red, "!json");
            if (c.in.malformed and c.opt.bad_flag and avail_total >= 11) out.put(" ");
            if (c.opt.bad_flag) c.styled(out, .red, "!flag");
        }
    }
    out.gap = "  ";
}

/// True when the last colour sequence in `s` is not a reset, i.e. a cut left a colour switched on.
fn colourOpen(s: []const u8) bool {
    const last = std.mem.lastIndexOf(u8, s, "\x1b[") orelse return false;
    return !std.mem.startsWith(u8, s[last..], "\x1b[0m");
}

pub const fallback_json = "ggccstatus !json\n";
pub const fallback_panic = "ggccstatus !panic\n";

/// Render into `storage` and return the bytes to write. Always at least one non-empty line.
pub fn render(in: *const Input, opt: Options, env: Env, storage: *[out_cap]u8) []const u8 {
    const color: ColorMode = if (env.no_color) .none else switch (opt.color) {
        .auto => .c16,
        else => opt.color,
    };
    const c = Ctx{ .in = in, .opt = opt, .env = env, .color = color };
    // Keep room for the final reset and newline whatever happens above.
    var out = Buf{ .buf = storage[0 .. out_cap - 16] };

    const cols: usize = env.columns orelse 80;
    const reserve: usize = 4 + 2 * @as(usize, opt.padding);
    const avail: usize = if (cols > reserve + 10) cols - reserve else 10;

    if (in.malformed and in.isEmpty()) {
        // The markers are the message here, so they are kept whole and the program name gives
        // way first. The narrowest line allowed (10 columns) still holds "!json!flag".
        const markers_w: usize = if (opt.bad_flag) 11 else 5;
        if (avail >= 10 + 1 + markers_w) {
            c.styled(&out, .dim, "ggccstatus");
            out.put(" ");
        }
        c.styled(&out, .red, "!json");
        if (opt.bad_flag) {
            if (avail >= markers_w) out.put(" ");
            c.styled(&out, .red, "!flag");
        }
    } else if (opt.lines >= 2) {
        fitLine(&c, &out, .usage, avail, false);
        const first_end = out.len;
        out.put("\n");
        const second_start = out.len;
        fitLine(&c, &out, .info, avail, true);
        if (out.len == second_start) {
            // Nothing on the second line: drop the newline between them.
            out.len = first_end;
        } else if (first_end == 0) {
            // Nothing on the first line: keep only the second.
            @memmove(out.buf[0 .. out.len - second_start], out.buf[second_start..out.len]);
            out.len -= second_start;
        }
    } else {
        fitLine(&c, &out, .all, avail, true);
    }

    if (out.len == 0) out.put("ggccstatus");
    var tail = Buf{ .buf = storage[0..out_cap], .len = out.len };
    tail.put("\n");
    return tail.slice();
}

// ---------------------------------------------------------------------------------------------

const testing = std.testing;

fn renderTest(json: []const u8, opt: Options, env: Env, storage: *[out_cap]u8) []const u8 {
    var in: Input = undefined;
    scan.scan(json, &in);
    return render(&in, opt, env, storage);
}

const steady =
    \\{"cwd":"C:\\Users\\user\\source\\ggccstatus","version":"2.1.336","model":{"id":"claude-fable-5-2","display_name":"Fable 5.2"},
    \\"effort":{"level":"medium"},"cost":{"total_lines_added":321,"total_lines_removed":50,"total_duration_ms":3293507},
    \\"context_window":{"used_percentage":39},
    \\"rate_limits":{"five_hour":{"used_percentage":62,"resets_at":1000009360},"seven_day":{"used_percentage":41,"resets_at":1000266400}}}
;
const plain_env = Env{ .now = 1000000000, .columns = 200, .no_color = true, .home = "C:\\Users\\user", .branch = "main", .windows = true };

test "steady state, wide, no colour" {
    var buf: [out_cap]u8 = undefined;
    const out = renderTest(steady, .{}, plain_env, &buf);
    try testing.expectEqualStrings(
        "ctx \u{2588}\u{2588}\u{2588}\u{258F}\u{2591}\u{2591}\u{2591}\u{2591} 39%  5h \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2591}\u{2591}\u{2591} 62% \u{25B2}+14% 2h36m  7d \u{2588}\u{2588}\u{2588}\u{258E}\u{2591}\u{2591}\u{2591}\u{2591} 41% \u{25BC}-15% 3d2h  Fable 5.2 medium  ~\\source\\ggccstatus  main +321 -50  54m  v2.1.336\n",
        out,
    );
}

test "session start: null context, no usage" {
    var buf: [out_cap]u8 = undefined;
    const out = renderTest(
        \\{"cwd":"C:\\Users\\user\\source\\ggccstatus","version":"2.1.336","model":{"display_name":"Fable 5.2"},"effort":{"level":"medium"},
        \\"cost":{"total_lines_added":0,"total_lines_removed":0},"context_window":{"used_percentage":null}}
    , .{}, plain_env, &buf);
    try testing.expectEqualStrings(
        "ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  Fable 5.2 medium  ~\\source\\ggccstatus  main  v2.1.336\n",
        out,
    );
}

test "truncation keeps the three percentages and never exceeds the width" {
    var buf: [out_cap]u8 = undefined;
    var cols: u32 = 14;
    while (cols <= 200) : (cols += 1) {
        var env = plain_env;
        env.columns = cols;
        const out = renderTest(steady, .{}, env, &buf);
        const avail: usize = if (cols > 14) cols - 4 else 10;
        try testing.expect(displayWidth(out[0 .. out.len - 1]) <= avail);
        if (avail >= 23) {
            try testing.expect(std.mem.indexOf(u8, out, "39%") != null);
            try testing.expect(std.mem.indexOf(u8, out, "62%") != null);
            try testing.expect(std.mem.indexOf(u8, out, "41%") != null);
        }
    }
    var env = plain_env;
    env.columns = 49;
    try testing.expectEqualStrings(
        "ctx \u{2588}\u{258C}\u{2591}\u{2591} 39%  5h \u{2588}\u{2588}\u{258C}\u{2591} 62%  7d \u{2588}\u{258B}\u{2591}\u{2591} 41%\n",
        renderTest(steady, .{}, env, &buf),
    );
    env.columns = 30;
    try testing.expectEqualStrings("ctx 39%  5h 62%  7d 41%\n", renderTest(steady, .{}, env, &buf));
}

test "countdown and pace are omitted for missing, past or implausible reset times" {
    var buf: [out_cap]u8 = undefined;
    const base = "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":62,\"resets_at\":";
    const env = Env{ .now = 1000000000, .columns = 200, .no_color = true, .windows = false };
    try testing.expectEqualStrings("ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  5h \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2591}\u{2591}\u{2591} 62%\n", renderTest(base ++ "null}}}", .{}, env, &buf));
    try testing.expectEqualStrings("ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  5h \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2591}\u{2591}\u{2591} 62%\n", renderTest(base ++ "999999999}}}", .{}, env, &buf));
    try testing.expectEqualStrings("ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  5h \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2591}\u{2591}\u{2591} 62%\n", renderTest(base ++ "1000090000}}}", .{}, env, &buf));
    // Under a minute left: pace 62 - 100 is 38 behind, countdown shows <1m.
    try testing.expectEqualStrings("ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  5h \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2591}\u{2591}\u{2591} 62% \u{25BC}-38% <1m\n", renderTest(base ++ "1000000030}}}", .{}, env, &buf));
}

test "control characters and escape sequences are stripped from echoed text" {
    var buf: [out_cap]u8 = undefined;
    const env = Env{ .now = 0, .columns = 200, .no_color = true, .windows = false, .branch = "ma\x1b]52;c;AAAA\x07in\u{202E}x" };
    const out = renderTest(
        \\{"cwd":"/tmp/a\u001b[31mb\u009b2Jc\u0007","model":{"display_name":"M\u001b]8;;http://x\u001b\\odel"},"version":"1\n2"}
    , .{}, env, &buf);
    for (out[0 .. out.len - 1]) |b| try testing.expect(b >= 0x20 and b != 0x7F);
    try testing.expect(std.mem.indexOf(u8, out, "\u{9b}") == null);
    try testing.expect(std.mem.indexOf(u8, out, "\u{202E}") == null);
    try testing.expectEqualStrings(
        "ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  M]8;;http://x\\odel  /tmp/a[31mb2Jc  ma]52;c;AAAAinx  v12\n",
        out,
    );
}

test "malformed input: fallback line, or partial line with marker" {
    var buf: [out_cap]u8 = undefined;
    const env = Env{ .now = 0, .columns = 200, .no_color = true, .windows = false };
    try testing.expectEqualStrings("ggccstatus !json\n", renderTest("", .{}, env, &buf));
    try testing.expectEqualStrings("ggccstatus !json !flag\n", renderTest("not json", .{ .bad_flag = true }, env, &buf));
    // Narrow terminals: the program name goes first, the markers never do.
    var narrow = env;
    const cut_cases = [_]struct { u32, bool, []const u8 }{
        .{ 26, true, "ggccstatus !json !flag\n" }, .{ 25, true, "!json !flag\n" },
        .{ 15, true, "!json !flag\n" },            .{ 14, true, "!json!flag\n" },
        .{ 1, true, "!json!flag\n" },              .{ 20, false, "ggccstatus !json\n" },
        .{ 19, false, "!json\n" },                 .{ 1, false, "!json\n" },
    };
    for (cut_cases) |case| {
        narrow.columns = case[0];
        try testing.expectEqualStrings(case[2], renderTest("", .{ .bad_flag = case[1] }, narrow, &buf));
    }
    // The same holds when some fields were read before the input broke.
    const partial = "{\"context_window\":{\"used_percentage\":50},\"cwd\":\"/x";
    narrow.columns = 14;
    try testing.expectEqualStrings("!json!flag\n", renderTest(partial, .{ .bad_flag = true }, narrow, &buf));
    narrow.columns = 15;
    try testing.expectEqualStrings("!json !flag\n", renderTest(partial, .{ .bad_flag = true }, narrow, &buf));
    narrow.columns = 14;
    try testing.expectEqualStrings("50% !json\n", renderTest(partial, .{}, narrow, &buf));
    try testing.expectEqualStrings(
        "ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  Opus  !json\n",
        renderTest("{\"model\":{\"display_name\":\"Opus\"},\"cwd\":\"/x", .{}, env, &buf),
    );
    try testing.expectEqualStrings(
        "ctx \u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591}\u{2591} \u{2013}  !flag\n",
        renderTest("{}", .{ .bad_flag = true }, env, &buf),
    );
}

test "colour output: every coloured run is closed" {
    var buf: [out_cap]u8 = undefined;
    var env = plain_env;
    env.no_color = false;
    inline for (.{ ColorMode.auto, ColorMode.c256, ColorMode.truecolor }) |mode| {
        const out = renderTest(steady, .{ .color = mode }, env, &buf);
        var opens: usize = 0;
        var closes: usize = 0;
        var i: usize = 0;
        while (std.mem.indexOfPos(u8, out, i, "\x1b[")) |p| {
            if (std.mem.startsWith(u8, out[p..], "\x1b[0m")) closes += 1 else opens += 1;
            i = p + 2;
        }
        try testing.expect(opens > 0 and opens == closes);
        try testing.expect(out[out.len - 1] == '\n');
    }
    const none = renderTest(steady, .{ .color = .none }, env, &buf);
    try testing.expect(std.mem.indexOf(u8, none, "\x1b") == null);
}

test "ascii mode, two lines, segment selection, bar width" {
    var buf: [out_cap]u8 = undefined;
    try testing.expectEqualStrings(
        "ctx ###----- 39%  5h #####--- 62% ^+14% 2h36m  7d ###----- 41% v-15% 3d2h  Fable 5.2 medium  ~\\source\\ggccstatus  main +321 -50  54m  v2.1.336\n",
        renderTest(steady, .{ .ascii = true }, plain_env, &buf),
    );
    try testing.expectEqualStrings(
        "ctx \u{2588}\u{2588}\u{2588}\u{258F}\u{2591}\u{2591}\u{2591}\u{2591} 39%  5h \u{2588}\u{2588}\u{2588}\u{2588}\u{2588}\u{2591}\u{2591}\u{2591} 62% \u{25B2}+14% 2h36m  7d \u{2588}\u{2588}\u{2588}\u{258E}\u{2591}\u{2591}\u{2591}\u{2591} 41% \u{25BC}-15% 3d2h\nFable 5.2 medium  ~\\source\\ggccstatus  main +321 -50  54m  v2.1.336\n",
        renderTest(steady, .{ .lines = 2 }, plain_env, &buf),
    );
    const only = (@as(u16, 1) << @intFromEnum(Seg.ctx)) | (@as(u16, 1) << @intFromEnum(Seg.model));
    try testing.expectEqualStrings("ctx 39%  Fable 5.2\n", renderTest(steady, .{ .segments = only, .bar = 0 }, plain_env, &buf));
}

test "pace sign, arrow and colour at even burn and either side" {
    var buf: [out_cap]u8 = undefined;
    // Five-hour window with 9000 s left: 50% elapsed. Only the 5h segment is selected.
    const base = "{\"rate_limits\":{\"five_hour\":{\"used_percentage\":";
    const tail = ",\"resets_at\":1000009000}}}";
    const env = Env{ .now = 1000000000, .columns = 200, .no_color = true, .windows = false };
    const five = @as(u16, 1) << @intFromEnum(Seg.five);
    const ascii = Options{ .ascii = true, .bar = 0, .segments = five };
    try testing.expectEqualStrings("5h 50% ^+0% 2h30m\n", renderTest(base ++ "50" ++ tail, ascii, env, &buf));
    try testing.expectEqualStrings("5h 49% v-1% 2h30m\n", renderTest(base ++ "49" ++ tail, ascii, env, &buf));
    try testing.expectEqualStrings("5h 100% ^+50% 2h30m\n", renderTest(base ++ "100" ++ tail, ascii, env, &buf));
    try testing.expectEqualStrings("5h 0% v-50% 2h30m\n", renderTest(base ++ "0" ++ tail, ascii, env, &buf));
    try testing.expectEqualStrings("5h 50% \u{25B2}+0% 2h30m\n", renderTest(base ++ "50" ++ tail, .{ .bar = 0, .segments = five }, env, &buf));
    try testing.expectEqualStrings("5h 49% \u{25BC}-1% 2h30m\n", renderTest(base ++ "49" ++ tail, .{ .bar = 0, .segments = five }, env, &buf));
    // Colour on each side of the sign boundary and at the 4/5 step: dim at +0 and +4, green at -1.
    var col = env;
    col.no_color = false;
    const c16 = Options{ .color = .c16, .bar = 0, .segments = five };
    try testing.expect(std.mem.indexOf(u8, renderTest(base ++ "50" ++ tail, c16, col, &buf), "\x1b[2m\u{25B2}+0%\x1b[0m") != null);
    try testing.expect(std.mem.indexOf(u8, renderTest(base ++ "54" ++ tail, c16, col, &buf), "\x1b[2m\u{25B2}+4%\x1b[0m") != null);
    try testing.expect(std.mem.indexOf(u8, renderTest(base ++ "49" ++ tail, c16, col, &buf), "\x1b[32m\u{25BC}-1%\x1b[0m") != null);
}

test "cwd shortening and home matching" {
    var buf: [out_cap]u8 = undefined;
    const lin = Env{ .now = 0, .columns = 200, .no_color = true, .windows = false, .home = "/home/u" };
    const only = (@as(u16, 1) << @intFromEnum(Seg.cwd));
    const o = Options{ .segments = only };
    try testing.expectEqualStrings("~\n", renderTest("{\"cwd\":\"/home/u\"}", o, lin, &buf));
    try testing.expectEqualStrings("~/src\n", renderTest("{\"cwd\":\"/home/u/src/\"}", o, lin, &buf));
    try testing.expectEqualStrings("/home/user2/src\n", renderTest("{\"cwd\":\"/home/user2/src\"}", o, lin, &buf));
    try testing.expectEqualStrings("/Home/u/src\n", renderTest("{\"cwd\":\"/Home/u/src\"}", o, lin, &buf));
    try testing.expectEqualStrings(
        "\u{2026}/deeply-nested-directory/final-component\n",
        renderTest("{\"cwd\":\"/home/u/a-rather-long-directory-name/deeply-nested-directory/final-component\"}", o, lin, &buf),
    );
    const win = Env{ .now = 0, .columns = 200, .no_color = true, .windows = true, .home = "C:\\Users\\User\\" };
    try testing.expectEqualStrings("~/src\n", renderTest("{\"cwd\":\"c:/users/user/src\"}", o, win, &buf));
    try testing.expectEqualStrings("C:\\Users\\username\n", renderTest("{\"cwd\":\"C:\\\\Users\\\\username\"}", o, win, &buf));
}

test "profile name" {
    var buf: [out_cap]u8 = undefined;
    const only = (@as(u16, 1) << @intFromEnum(Seg.profile)) | (@as(u16, 1) << @intFromEnum(Seg.model));
    var env = Env{ .now = 0, .columns = 200, .no_color = true, .windows = true, .config_dir = "C:\\Users\\u\\.claude-desktop" };
    const json = "{\"model\":{\"display_name\":\"M\"}}";
    try testing.expectEqualStrings("M  [desktop]\n", renderTest(json, .{ .segments = only }, env, &buf));
    env.config_dir = "C:\\Users\\u\\.claude\\";
    try testing.expectEqualStrings("M\n", renderTest(json, .{ .segments = only }, env, &buf));
    env.config_dir = "/opt/cfg";
    try testing.expectEqualStrings("M  [cfg]\n", renderTest(json, .{ .segments = only }, env, &buf));
}
