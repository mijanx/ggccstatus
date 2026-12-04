//! Command-line flags (PLAN.md 6.7). Pure: the OS layer feeds arguments in one at a time.
//! Nothing here can fail: an unknown flag or invalid value keeps the default and sets `bad_flag`.
const std = @import("std");
const render = @import("render.zig");

pub const Options = render.Options;

pub const Action = enum { render, version, help };

pub const max_flags = 32;

pub const help_text =
    \\ggccstatus - status line for Claude Code. Reads the statusline JSON on stdin, writes one line.
    \\
    \\  --lines=1|2          one line (default), or usage on line 1 and the rest on line 2
    \\  --color=auto|16|256|true|none
    \\  --segments=a+b+...   any of: ctx 5h 7d model effort profile cwd branch lines elapsed version
    \\  --bar=0|4..16        bar width in cells for all three bars (default 8, 0 hides them)
    \\  --ascii              ASCII bars and symbols (names and paths are shown as they are)
    \\  --padding=0..8       must match "padding" in the statusLine setting (default 0)
    \\  --no-git             do not read .git to find the branch
    \\  --version, --help
    \\
    \\settings.json:  "statusLine": { "type": "command", "command": "C:/path/to/ggccstatus.exe" }
    \\
;

fn parseUint(s: []const u8) ?u32 {
    if (s.len == 0 or s.len > 4) return null;
    var v: u32 = 0;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return null;
        v = v * 10 + (ch - '0');
    }
    return v;
}

fn eql(a: []const u8, comptime b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

fn parseSegments(value: []const u8) ?u16 {
    if (value.len == 0) return null;
    var mask: u16 = 0;
    var start: usize = 0;
    while (start <= value.len) {
        const end = std.mem.indexOfScalarPos(u8, value, start, '+') orelse value.len;
        const name = value[start..end];
        var found = false;
        for (render.seg_names, 0..) |n, i| {
            if (std.mem.eql(u8, name, n)) {
                mask |= @as(u16, 1) << @intCast(i);
                found = true;
                break;
            }
        }
        if (!found) return null;
        start = end + 1;
    }
    return mask;
}

/// Apply one argument (not the program name) to `opt`.
pub fn apply(opt: *Options, arg: []const u8) Action {
    if (arg.len < 3 or arg[0] != '-' or arg[1] != '-') {
        opt.bad_flag = true;
        return .render;
    }
    const body = arg[2..];
    const eq = std.mem.indexOfScalar(u8, body, '=');
    const name = if (eq) |i| body[0..i] else body;
    const value: ?[]const u8 = if (eq) |i| body[i + 1 ..] else null;

    if (value == null) {
        if (eql(name, "ascii")) {
            opt.ascii = true;
        } else if (eql(name, "no-git")) {
            opt.no_git = true;
        } else if (eql(name, "version")) {
            return .version;
        } else if (eql(name, "help")) {
            return .help;
        } else opt.bad_flag = true;
        return .render;
    }

    const v = value.?;
    if (eql(name, "lines")) {
        if (eql(v, "1")) opt.lines = 1 else if (eql(v, "2")) opt.lines = 2 else opt.bad_flag = true;
    } else if (eql(name, "color")) {
        if (eql(v, "auto")) {
            opt.color = .auto;
        } else if (eql(v, "16")) {
            opt.color = .c16;
        } else if (eql(v, "256")) {
            opt.color = .c256;
        } else if (eql(v, "true")) {
            opt.color = .truecolor;
        } else if (eql(v, "none")) {
            opt.color = .none;
        } else opt.bad_flag = true;
    } else if (eql(name, "segments")) {
        if (parseSegments(v)) |mask| opt.segments = mask else opt.bad_flag = true;
    } else if (eql(name, "bar")) {
        const n = parseUint(v);
        if (n != null and (n.? == 0 or (n.? >= 4 and n.? <= 16))) opt.bar = @intCast(n.?) else opt.bad_flag = true;
    } else if (eql(name, "padding")) {
        const n = parseUint(v);
        if (n != null and n.? <= 8) opt.padding = @intCast(n.?) else opt.bad_flag = true;
    } else opt.bad_flag = true;
    return .render;
}

const testing = std.testing;

test "valid flags" {
    var o = Options{};
    for ([_][]const u8{ "--lines=2", "--color=256", "--segments=ctx+5h+7d+model", "--bar=12", "--ascii", "--padding=2", "--no-git" }) |a| {
        try testing.expectEqual(Action.render, apply(&o, a));
    }
    try testing.expect(!o.bad_flag);
    try testing.expectEqual(@as(u8, 2), o.lines);
    try testing.expectEqual(render.ColorMode.c256, o.color);
    try testing.expectEqual(@as(u16, 0b1111), o.segments);
    try testing.expectEqual(@as(u8, 12), o.bar);
    try testing.expect(o.ascii and o.no_git);
    try testing.expectEqual(@as(u8, 2), o.padding);
    try testing.expectEqual(Action.version, apply(&o, "--version"));
    try testing.expectEqual(Action.help, apply(&o, "--help"));
}

test "every segment name maps to its own bit" {
    for (render.seg_names, 0..) |name, i| {
        var buf: [32]u8 = undefined;
        const prefix = "--segments=";
        @memcpy(buf[0..prefix.len], prefix);
        @memcpy(buf[prefix.len..][0..name.len], name);
        var o = Options{};
        try testing.expectEqual(Action.render, apply(&o, buf[0 .. prefix.len + name.len]));
        try testing.expect(!o.bad_flag);
        try testing.expectEqual(@as(u16, 1) << @intCast(i), o.segments);
        try testing.expectEqualStrings(name, render.seg_names[@intFromEnum(@as(render.Seg, @enumFromInt(i)))]);
    }
    // The spelling of every segment, pinned independently of the table's order.
    const S = render.Seg;
    const spelled = [_]struct { S, []const u8 }{
        .{ S.ctx, "ctx" },         .{ S.five, "5h" },       .{ S.week, "7d" },     .{ S.model, "model" },
        .{ S.effort, "effort" },   .{ S.profile, "profile" }, .{ S.cwd, "cwd" },   .{ S.branch, "branch" },
        .{ S.lines, "lines" },     .{ S.elapsed, "elapsed" }, .{ S.version, "version" },
    };
    try testing.expectEqual(render.seg_names.len, spelled.len);
    for (spelled) |pair| try testing.expectEqualStrings(pair[1], render.seg_names[@intFromEnum(pair[0])]);
}

test "invalid flags keep defaults and set the marker" {
    const bad = [_][]const u8{
        "",             "x",              "-a",          "--",           "--nope",        "--lines=3",   "--lines=",
        "--color=blue", "--segments=",    "--segments=ctx+", "--segments=ctx,5h", "--bar=3", "--bar=17",    "--bar=99999",
        "--padding=9",  "--ascii=1",      "--lines",     "--bar=-1",     "--version=1",   "C:/Program Files/Git/lines=2",
    };
    for (bad) |a| {
        var o = Options{};
        try testing.expectEqual(Action.render, apply(&o, a));
        try testing.expect(o.bad_flag);
        o.bad_flag = false;
        try testing.expectEqual(Options{}, o);
    }
}
