//! Development tool for experiments/rattle-renderer (research spike, never shipped).
//! Turns inputs into the structured frames that the Rattle renderer reads, each paired with what the
//! Zig renderer prints for the same input. build.sh here builds it from a copy of the repository's sources, so that
//! it can reach tests/ and fixtures/. Output goes to stderr for the same reason as there.
//!
//!   rattle_oracle golden                every golden case that is a rendering
//!   rattle_oracle random SEED COUNT     random structured inputs, options and environments
//!   rattle_oracle codepoints FROM TO    one frame per code point, which pins its width and safety
//!
//! Each record is: name length (u32), name, frame length (u32), frame, output length (u32), output.
//! Integers are little-endian. `encodeFrame` below defines the frame.
const std = @import("std");
const scan = @import("src/scan.zig");
const render = @import("src/render.zig");
const cases = @import("tests/cases.zig");

var out_buf: [1 << 20]u8 = undefined;
var out_len: usize = 0;

fn flush() void {
    std.debug.print("{s}", .{out_buf[0..out_len]});
    out_len = 0;
}

fn put(bytes: []const u8) void {
    if (out_len + bytes.len > out_buf.len) flush();
    @memcpy(out_buf[out_len..][0..bytes.len], bytes);
    out_len += bytes.len;
}

fn putChunk(bytes: []const u8) void {
    var n: [4]u8 = undefined;
    std.mem.writeInt(u32, &n, @intCast(bytes.len), .little);
    put(&n);
    put(bytes);
}

const Frame = struct {
    buf: [16384]u8 = undefined,
    len: usize = 0,

    fn int(self: *Frame, comptime T: type, v: T) void {
        std.mem.writeInt(T, self.buf[self.len..][0..@sizeOf(T)], v, .little);
        self.len += @sizeOf(T);
    }

    fn str(self: *Frame, s: []const u8) void {
        self.int(u16, @intCast(s.len));
        @memcpy(self.buf[self.len..][0..s.len], s);
        self.len += s.len;
    }
};

fn bit(b: bool, comptime n: u4) u16 {
    return if (b) @as(u16, 1) << n else 0;
}

/// Options that main.zig resolves from flags and the environment arrive resolved: the colour mode
/// (0 none, 1 sixteen, 2 256, 3 truecolor) and the width (80 if unknown).
fn encodeFrame(f: *Frame, in: *const scan.Input, opt: render.Options, env: render.Env) void {
    f.len = 0;
    f.int(u16, bit(in.malformed, 0) | bit(opt.bad_flag, 1) | bit(opt.ascii, 2) | bit(env.windows, 3) |
        bit(in.ctx_pct != null, 4) | bit(in.five_pct != null, 5) | bit(in.five_reset != null, 6) |
        bit(in.week_pct != null, 7) | bit(in.week_reset != null, 8) | bit(in.lines_added != null, 9) |
        bit(in.lines_removed != null, 10) | bit(in.duration_ms != null, 11) | bit(in.wt_branch.has(), 12));
    const color: u8 = if (env.no_color) 0 else switch (opt.color) {
        .none => 0,
        .auto, .c16 => 1,
        .c256 => 2,
        .truecolor => 3,
    };
    f.int(u8, color);
    f.int(u8, opt.lines);
    f.int(u8, opt.bar);
    f.int(u8, opt.padding);
    f.int(u16, opt.segments);
    f.int(u32, env.columns orelse 80);
    f.int(u8, in.ctx_pct orelse 0);
    f.int(u8, in.five_pct orelse 0);
    f.int(u8, in.week_pct orelse 0);
    f.int(u64, @intCast(in.five_reset orelse 0));
    f.int(u64, @intCast(in.week_reset orelse 0));
    f.int(u64, @intCast(env.now));
    f.int(u64, in.lines_added orelse 0);
    f.int(u64, in.lines_removed orelse 0);
    f.int(u64, in.duration_ms orelse 0);
    f.str(in.model_name.slice());
    f.str(in.model_id.slice());
    f.str(in.effort.slice());
    f.str(in.version.slice());
    f.str(in.cwd.slice());
    f.str(in.ws_dir.slice());
    f.str(env.branch);
    f.str(env.home);
    f.str(env.config_dir);
}

fn record(name: []const u8, in: *const scan.Input, opt: render.Options, env: render.Env) void {
    var f = Frame{};
    encodeFrame(&f, in, opt, env);
    var storage: [render.out_cap]u8 = undefined;
    const out = render.render(in, opt, env, &storage);
    putChunk(name);
    putChunk(f.buf[0..f.len]);
    putChunk(out);
}

// ---- random inputs ----------------------------------------------------------------------------

const pieces = [_][]const u8{
    "a",        "b7",           "/",        "/",        "\\",       "-",            "main",     "feature", "src",
    " ",        ".",            "Claude",   "\u{9879}", "\u{1F600}", "e\u{0301}",   "\u{200B}", "\u{202E}", "\x1b[31m",
    "\x07",     "\u{9b}",       "\xff",     "\xe2\x80", "\xc2",     "\u{2705}",     "\u{FE0F}", "\u{00AD}", "Z",
    "\xed\xa0\x80", "\xf0\x82\x82\xac", "\xc0\x80", "\xf4\x90\x80\x80", "\u{10FFFF}", "\u{FFFD}", "home", "user", "\n",
};

fn text(r: std.Random, buf: []u8) usize {
    const target = switch (r.uintLessThan(u8, 8)) {
        0 => return 0,
        1, 2, 3 => r.uintLessThan(usize, 12),
        4, 5, 6 => r.uintLessThan(usize, 60),
        else => r.uintLessThan(usize, buf.len + 1),
    };
    const plain = r.boolean();
    var n: usize = 0;
    while (n < target) {
        const p = pieces[r.uintLessThan(usize, if (plain) 10 else pieces.len)];
        if (n + p.len > buf.len) break;
        @memcpy(buf[n..][0..p.len], p);
        n += p.len;
    }
    return n;
}

fn field(r: std.Random, s: anytype) void {
    s.* = .{};
    if (r.uintLessThan(u8, 4) == 0) return;
    s.present = true;
    s.len = text(r, &s.buf);
}

fn pct(r: std.Random) ?u8 {
    if (r.uintLessThan(u8, 5) == 0) return null;
    return r.uintAtMost(u8, 100);
}

fn count(r: std.Random, max: u64) ?u64 {
    return switch (r.uintLessThan(u8, 6)) {
        0 => null,
        1 => 0,
        2, 3 => r.uintAtMost(u64, 2000),
        4 => r.uintAtMost(u64, 100_000_000),
        else => r.uintAtMost(u64, max),
    };
}

fn reset(r: std.Random, now: i64, window: i64) ?i64 {
    const v: i64 = switch (r.uintLessThan(u8, 8)) {
        0 => return null,
        1 => now + window + 55 + r.uintLessThan(u8, 10),
        2 => now - 3 + r.uintLessThan(u8, 66),
        3 => r.intRangeAtMost(i64, 1, 1_000_000_000_000),
        else => now + r.intRangeAtMost(i64, 1, window),
    };
    return if (v > 0) v else 1;
}

fn random(seed: u64, n: usize) void {
    var prng = std.Random.DefaultPrng.init(seed);
    const r = prng.random();
    var i: usize = 0;
    while (i < n) : (i += 1) {
        var in: scan.Input = .{};
        const now: i64 = if (r.uintLessThan(u8, 10) == 0) 0 else r.intRangeAtMost(i64, 1, 2_000_000_000);
        if (r.uintLessThan(u8, 20) != 0) {
            in.ctx_pct = pct(r);
            in.five_pct = pct(r);
            in.week_pct = pct(r);
            in.five_reset = reset(r, now, 18_000);
            in.week_reset = reset(r, now, 604_800);
            in.lines_added = count(r, 1_000_000_000_000_000);
            in.lines_removed = count(r, 1_000_000_000_000_000);
            in.duration_ms = count(r, 1_000_000_000_000_000);
            field(r, &in.model_name);
            field(r, &in.model_id);
            field(r, &in.effort);
            field(r, &in.version);
            field(r, &in.cwd);
            field(r, &in.ws_dir);
            field(r, &in.wt_branch);
        }
        in.malformed = r.uintLessThan(u8, 5) == 0;
        // The working directory is often inside the home directory, sometimes with other separators or case.
        var home: [64]u8 = undefined;
        var home_len = text(r, &home);
        if (r.boolean() and in.cwd.has()) {
            home_len = r.uintAtMost(usize, @min(home.len, in.cwd.len));
            @memcpy(home[0..home_len], in.cwd.buf[0..home_len]);
            for (home[0..home_len]) |*b| {
                if (r.uintLessThan(u8, 30) == 0) b.* ^= 0x20;
            }
        }
        var branch: [128]u8 = undefined;
        const branch_len = text(r, &branch);
        var config: [96]u8 = undefined;
        var config_len: usize = 0;
        if (r.boolean()) {
            const prefix = "/h/.claude-";
            @memcpy(config[0..prefix.len], prefix);
            config_len = r.uintAtMost(usize, prefix.len);
            config_len += text(r, config[config_len..]);
        }
        const env = render.Env{
            .now = now,
            .columns = switch (r.uintLessThan(u8, 6)) {
                0 => null,
                1 => 1 + r.uintLessThan(u32, 99_999),
                2, 3 => 1 + r.uintLessThan(u32, 60),
                else => 1 + r.uintLessThan(u32, 220),
            },
            .no_color = r.uintLessThan(u8, 3) == 0,
            .home = home[0..home_len],
            .config_dir = config[0..config_len],
            .branch = branch[0..branch_len],
            .windows = r.boolean(),
        };
        const opt = render.Options{
            .lines = 1 + r.uintLessThan(u8, 2),
            .color = @enumFromInt(r.uintLessThan(u3, 5)),
            .segments = if (r.boolean()) render.all_segments else r.uintAtMost(u16, render.all_segments),
            .bar = if (r.uintLessThan(u8, 5) == 0) 0 else 4 + r.uintLessThan(u8, 13),
            .ascii = r.uintLessThan(u8, 3) == 0,
            .padding = if (r.boolean()) 0 else r.uintAtMost(u8, 8),
            .bad_flag = r.uintLessThan(u8, 5) == 0,
        };
        record("random", &in, opt, env);
    }
}

/// Thirty copies of one character as the branch, which is cut at 48 columns: the output tells
/// unsafe and zero-width characters, one-column and two-column characters apart.
fn codepoints(from: u32, to: u32) void {
    var in: scan.Input = .{};
    in.cwd.present = true;
    in.cwd.len = 1;
    in.cwd.buf[0] = '/';
    const segs = @as(u16, 1) << @intFromEnum(render.Seg.branch);
    var cp = from;
    while (cp < to) : (cp += 1) {
        if (cp >= 0xD800 and cp <= 0xDFFF) continue;
        var enc: [4]u8 = undefined;
        const n = scan.encodeUtf8(@intCast(cp), &enc);
        var branch: [121]u8 = undefined;
        branch[0] = '|';
        var len: usize = 1;
        for (0..30) |_| {
            @memcpy(branch[len..][0..n], enc[0..n]);
            len += n;
        }
        const env = render.Env{ .now = 1, .columns = 200, .no_color = true, .branch = branch[0..len], .windows = false };
        record("codepoint", &in, .{ .segments = segs }, env);
    }
}

fn arg(args: []const [*:0]const u8, i: usize) []const u8 {
    return if (i < args.len) std.mem.span(args[i]) else "";
}

pub fn main(init: std.process.Init.Minimal) !void {
    const args = init.args.vector;
    const mode = arg(args, 1);
    if (std.mem.eql(u8, mode, "golden")) {
        for (cases.cases) |case| {
            var in: scan.Input = undefined;
            scan.scan(case.input, &in);
            record(case.name, &in, case.opt, case.env);
        }
    } else if (std.mem.eql(u8, mode, "random")) {
        random(try std.fmt.parseInt(u64, arg(args, 2), 10), try std.fmt.parseInt(usize, arg(args, 3), 10));
    } else if (std.mem.eql(u8, mode, "codepoints")) {
        codepoints(try std.fmt.parseInt(u32, arg(args, 2), 0), try std.fmt.parseInt(u32, arg(args, 3), 0));
    } else return error.UnknownMode;
    flush();
}
