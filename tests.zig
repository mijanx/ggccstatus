//! Test root: unit tests of every module plus fixture, truncation and mutation tests.
//! Run with tools/test.sh. Lives at the repository root so it can embed fixtures/.
const std = @import("std");
const scan = @import("src/scan.zig");
const render = @import("src/render.zig");
const flags = @import("src/flags.zig");
const git = @import("src/git.zig");
const os = @import("src/os.zig");
const cases = @import("tests/cases.zig");

test {
    _ = scan;
    _ = render;
    _ = flags;
    _ = git;
    _ = os;
    _ = cases;
}

const testing = std.testing;

pub const fixtures = [_][]const u8{
    @embedFile("fixtures/01-plain-rl-ctx-prompted-cache.json"),
    @embedFile("fixtures/02-plain-rl-ctx-prompted-cache-subdir.json"),
    @embedFile("fixtures/03-plain-no-rl-ctx-null.json"),
    @embedFile("fixtures/04-plain-rl-ctx-null.json"),
    @embedFile("fixtures/05-plain-rl-ctx-null-prompted.json"),
    @embedFile("fixtures/06-plain-rl-ctx-prompted-cache.json"),
    @embedFile("fixtures/07-plain-no-rl-ctx.json"),
    @embedFile("fixtures/08-plain-rl-ctx.json"),
    @embedFile("fixtures/09-worktree-no-rl-ctx-null.json"),
    @embedFile("fixtures/10-plain-rl-ctx-prompted.json"),
    @embedFile("fixtures/11-worktree-rl-ctx-null.json"),
};

// ---- reference comparison against std.json ----------------------------------------------------

fn get(v: std.json.Value, comptime path: []const []const u8) ?std.json.Value {
    var cur = v;
    inline for (path) |key| {
        switch (cur) {
            .object => |o| cur = o.get(key) orelse return null,
            else => return null,
        }
    }
    return cur;
}

fn refNumber(v: ?std.json.Value) ?f64 {
    const x = v orelse return null;
    return switch (x) {
        .integer => |i| @floatFromInt(i),
        .float => |f| f,
        // std.json keeps integers too large for i64 as text.
        .number_string => |s| std.fmt.parseFloat(f64, s) catch null,
        else => null,
    };
}

// The range and rounding rules are shared with the scanner on purpose (they are pinned by unit
// tests in src/scan.zig). What stays independent here is the parsing: std.json reads the number.
fn refPct(v: ?std.json.Value) ?u8 {
    return scan.toPct(refNumber(v));
}

fn refCount(v: ?std.json.Value) ?u64 {
    return scan.toCount(refNumber(v));
}

fn refEpoch(v: ?std.json.Value) ?i64 {
    return scan.toEpoch(refNumber(v));
}

/// Deepest bracket nesting in a JSON document, ignoring brackets inside strings.
fn maxNesting(data: []const u8) usize {
    var depth: usize = 0;
    var deepest: usize = 0;
    var in_string = false;
    var i: usize = 0;
    while (i < data.len) : (i += 1) {
        const b = data[i];
        if (in_string) {
            if (b == '\\') i += 1 else if (b == '"') in_string = false;
            continue;
        }
        switch (b) {
            '"' => in_string = true,
            '{', '[' => {
                depth += 1;
                deepest = @max(deepest, depth);
            },
            '}', ']' => depth -|= 1,
            else => {},
        }
    }
    return deepest;
}

fn expectStr(v: ?std.json.Value, actual: anytype) !void {
    const want: ?[]const u8 = if (v) |x| switch (x) {
        .string => |s| s,
        else => null,
    } else null;
    if (want) |w| {
        try testing.expect(actual.present);
        // The scanner caps length on a character boundary; within the cap it must match exactly.
        if (w.len <= actual.buf.len) {
            try testing.expectEqualStrings(w, actual.slice());
        } else {
            try testing.expect(std.mem.startsWith(u8, w, actual.slice()));
        }
    } else {
        try testing.expect(!actual.present);
    }
}

/// If std.json accepts `data` as an object, our scanner must accept it too and agree on every field.
fn compareWithReference(data: []const u8) !bool {
    var arena = std.heap.ArenaAllocator.init(testing.allocator);
    defer arena.deinit();
    const parsed = std.json.parseFromSliceLeaky(std.json.Value, arena.allocator(), data, .{
        .duplicate_field_behavior = .use_last,
    }) catch return false;
    if (parsed != .object) return false;

    var in: scan.Input = undefined;
    scan.scan(data, &in);
    if (in.malformed) {
        // The only accepted divergence: we refuse nesting deeper than max_depth.
        try testing.expect(maxNesting(data) > scan.max_depth);
        return false;
    }
    try testing.expectEqual(refPct(get(parsed, &.{ "context_window", "used_percentage" })), in.ctx_pct);
    try testing.expectEqual(refPct(get(parsed, &.{ "rate_limits", "five_hour", "used_percentage" })), in.five_pct);
    try testing.expectEqual(refEpoch(get(parsed, &.{ "rate_limits", "five_hour", "resets_at" })), in.five_reset);
    try testing.expectEqual(refPct(get(parsed, &.{ "rate_limits", "seven_day", "used_percentage" })), in.week_pct);
    try testing.expectEqual(refEpoch(get(parsed, &.{ "rate_limits", "seven_day", "resets_at" })), in.week_reset);
    try testing.expectEqual(refCount(get(parsed, &.{ "cost", "total_lines_added" })), in.lines_added);
    try testing.expectEqual(refCount(get(parsed, &.{ "cost", "total_lines_removed" })), in.lines_removed);
    try testing.expectEqual(refCount(get(parsed, &.{ "cost", "total_duration_ms" })), in.duration_ms);
    try expectStr(get(parsed, &.{ "model", "display_name" }), &in.model_name);
    try expectStr(get(parsed, &.{ "model", "id" }), &in.model_id);
    try expectStr(get(parsed, &.{ "effort", "level" }), &in.effort);
    try expectStr(get(parsed, &.{"version"}), &in.version);
    try expectStr(get(parsed, &.{"cwd"}), &in.cwd);
    try expectStr(get(parsed, &.{ "workspace", "current_dir" }), &in.ws_dir);
    try expectStr(get(parsed, &.{ "worktree", "branch" }), &in.wt_branch);
    return true;
}

// ---- output invariants ------------------------------------------------------------------------

/// Properties every rendered output must have, whatever the input (PLAN.md rules 6 and 7).
fn checkOutput(out: []const u8, env: render.Env, opt: render.Options) !void {
    try testing.expect(out.len >= 2);
    try testing.expect(out[out.len - 1] == '\n');
    try testing.expect(std.unicode.utf8ValidateSlice(out));
    // Nothing invisible or direction-changing survives sanitising (rule 7). ESC is checked below,
    // because our own colour sequences use it.
    var view = std.unicode.Utf8View.initUnchecked(out[0 .. out.len - 1]);
    var cps = view.iterator();
    while (cps.nextCodepoint()) |cp| {
        if (cp == 0x1B or cp == '\n') continue;
        try testing.expect(!render.isUnsafe(cp));
    }
    const cols: usize = env.columns orelse 80;
    const reserve: usize = 4 + 2 * @as(usize, opt.padding);
    const avail: usize = if (cols > reserve + 10) cols - reserve else 10;
    var line_count: usize = 0;
    var it = std.mem.splitScalar(u8, out[0 .. out.len - 1], '\n');
    while (it.next()) |line| {
        line_count += 1;
        try testing.expect(render.displayWidth(line) > 0);
        try testing.expect(render.displayWidth(line) <= avail);
        // Colour is balanced on every line, including one that was cut hard at the width limit.
        var opens: usize = 0;
        var closes: usize = 0;
        var at: usize = 0;
        var last_is_reset = true;
        while (std.mem.indexOfPos(u8, line, at, "\x1b[")) |p| {
            last_is_reset = std.mem.startsWith(u8, line[p..], "\x1b[0m");
            if (last_is_reset) closes += 1 else opens += 1;
            at = p + 2;
        }
        try testing.expect(opens == closes and last_is_reset);
        var i: usize = 0;
        while (i < line.len) : (i += 1) {
            const b = line[i];
            if (b == 0x1B) {
                // Only our own SGR sequences may appear: ESC [ digits/semicolons m
                try testing.expect(!env.no_color and opt.color != .none);
                try testing.expect(i + 1 < line.len and line[i + 1] == '[');
                i += 2;
                while (i < line.len and line[i] != 'm') : (i += 1) {
                    try testing.expect((line[i] >= '0' and line[i] <= '9') or line[i] == ';');
                }
                try testing.expect(i < line.len);
                continue;
            }
            try testing.expect(b >= 0x20 and b != 0x7F);
            // C1 controls encoded in UTF-8 are C2 80..C2 9F.
            if (b == 0xC2 and i + 1 < line.len) try testing.expect(line[i + 1] >= 0xA0);
        }
    }
    try testing.expect(line_count >= 1 and line_count <= opt.lines);
}

fn runOne(data: []const u8, env: render.Env, opt: render.Options) !void {
    var in: scan.Input = undefined;
    scan.scan(data, &in);
    var storage: [render.out_cap]u8 = undefined;
    try checkOutput(render.render(&in, opt, env, &storage), env, opt);
}

const envs = [_]render.Env{
    .{ .now = 1796341000, .columns = 200, .no_color = true, .home = "C:\\Users\\user", .branch = "main", .windows = true },
    .{ .now = 1796341000, .columns = 60, .no_color = false, .home = "C:\\Users\\user", .branch = "feature/a-long-branch-name-that-goes-on", .windows = true },
    .{ .now = 1796341000, .columns = 24, .no_color = false, .home = "", .branch = "", .windows = false },
    .{ .now = 0, .columns = null, .no_color = true, .home = "/home/u", .config_dir = "/home/u/.claude-work", .branch = "x", .windows = false },
};
const opts = [_]render.Options{
    .{},
    .{ .lines = 2, .color = .truecolor, .padding = 2 },
    .{ .ascii = true, .bar = 16, .color = .c256, .bad_flag = true },
    .{ .bar = 0, .color = .none },
};

test "fixtures: well-formed and agree with the reference parser" {
    for (fixtures) |f| {
        var in: scan.Input = undefined;
        scan.scan(f, &in);
        try testing.expect(!in.malformed);
        try testing.expect(in.model_name.has() and in.cwd.has() and in.version.has());
        try testing.expect(try compareWithReference(f));
        for (envs) |e| for (opts) |o| try runOne(f, e, o);
    }
}

test "truncation at every byte offset never breaks the output" {
    for (fixtures) |f| {
        var n: usize = 0;
        while (n < f.len) : (n += 1) {
            try runOne(f[0..n], envs[n % envs.len], opts[(n / envs.len) % opts.len]);
        }
    }
}

test "seeded mutations: output invariants hold and valid documents match the reference" {
    var prng = std.Random.DefaultPrng.init(0x6767_6363_7374_6174);
    const r = prng.random();
    var buf: [8192]u8 = undefined;
    const interesting = "{}[]\",:\\\x00\x1b\x7f\xc2\x9b\xe2\x80\xae\xff 0123456789-+.eEnulltruefalse/u";
    var valid: usize = 0;
    var iter: usize = 0;
    while (iter < 40_000) : (iter += 1) {
        const src = fixtures[r.uintLessThan(usize, fixtures.len)];
        @memcpy(buf[0..src.len], src);
        var len = src.len;
        var edits = 1 + r.uintLessThan(usize, 4);
        while (edits > 0) : (edits -= 1) {
            const at = r.uintLessThan(usize, len);
            switch (r.uintLessThan(u8, 5)) {
                0 => buf[at] = r.int(u8),
                1 => buf[at] = interesting[r.uintLessThan(usize, interesting.len)],
                2 => { // delete a byte
                    @memmove(buf[at .. len - 1], buf[at + 1 .. len]);
                    len -= 1;
                },
                3 => { // insert a byte
                    std.mem.copyBackwards(u8, buf[at + 1 .. len + 1], buf[at..len]);
                    buf[at] = interesting[r.uintLessThan(usize, interesting.len)];
                    len += 1;
                },
                else => { // duplicate a short span elsewhere
                    const span = @min(1 + r.uintLessThan(usize, 24), len - at);
                    const to = r.uintLessThan(usize, len);
                    if (len + span <= buf.len) {
                        var tmp: [24]u8 = undefined;
                        @memcpy(tmp[0..span], buf[at..][0..span]);
                        std.mem.copyBackwards(u8, buf[to + span .. len + span], buf[to..len]);
                        @memcpy(buf[to..][0..span], tmp[0..span]);
                        len += span;
                    }
                },
            }
            if (len == 0) break;
        }
        const data = buf[0..len];
        try runOne(data, envs[iter % envs.len], opts[(iter / 7) % opts.len]);
        if (try compareWithReference(data)) valid += 1;
    }
    // The comparison must actually have been exercised on a meaningful share of inputs.
    try testing.expect(valid > 1000);
}

test "hostile strings in every echoed field" {
    const payloads = [_][]const u8{
        "\\u001b[2J\\u001b[H", "\\u001b]52;c;QUJD\\u0007", "\\u001b]8;;http://evil\\u001b\\\\link\\u001b]8;;\\u001b\\\\",
        "\\u009b31m",          "\\u202e\\u2066rtl",          "\\ud83d\\ude00\\ud83d\\ude00\\ud83d\\ude00",
        "\\u0000\\u0001\\u007f", "a\\nb\\rc\\td",            "\\ufeff\\u200b\\u200d",
    };
    var buf: [4096]u8 = undefined;
    for (payloads) |p| {
        var w: usize = 0;
        const parts = [_][]const u8{
            "{\"cwd\":\"/tmp/", p, "\",\"version\":\"", p, "\",\"model\":{\"display_name\":\"", p,
            "\"},\"effort\":{\"level\":\"", p, "\"},\"worktree\":{\"branch\":\"", p, "\"}}",
        };
        for (parts) |part| {
            @memcpy(buf[w..][0..part.len], part);
            w += part.len;
        }
        var in: scan.Input = undefined;
        scan.scan(buf[0..w], &in);
        try testing.expect(!in.malformed);
        for (envs) |e0| for (opts) |o| {
            var e = e0;
            e.branch = in.wt_branch.slice();
            e.config_dir = in.cwd.slice();
            var storage: [render.out_cap]u8 = undefined;
            try checkOutput(render.render(&in, o, e, &storage), e, o);
        };
    }
}
