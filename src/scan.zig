//! Single-pass JSON scanner for the Claude Code statusline payload (PLAN.md 6.1).
//! Extracts a fixed set of paths into `Input`; everything else is skipped structurally.
//! Pure: no OS calls, no allocation.
const std = @import("std");

pub fn Str(comptime cap: usize) type {
    return struct {
        buf: [cap]u8 = undefined,
        len: usize = 0,
        present: bool = false,
        /// The value was longer than the buffer and has been cut.
        truncated: bool = false,

        const Self = @This();

        pub fn slice(self: *const Self) []const u8 {
            return self.buf[0..self.len];
        }

        pub fn has(self: *const Self) bool {
            return self.present and self.len > 0;
        }

        fn clear(self: *Self) void {
            self.len = 0;
            self.present = false;
            self.truncated = false;
        }

        /// Append a whole UTF-8 sequence, or nothing if it does not fit. Returns false when full.
        fn append(self: *Self, bytes: []const u8) bool {
            if (bytes.len > cap - self.len) return false;
            @memcpy(self.buf[self.len..][0..bytes.len], bytes);
            self.len += bytes.len;
            return true;
        }
    };
}

pub const Input = struct {
    ctx_pct: ?u8 = null,
    five_pct: ?u8 = null,
    five_reset: ?i64 = null,
    week_pct: ?u8 = null,
    week_reset: ?i64 = null,
    model_name: Str(48) = .{},
    model_id: Str(48) = .{},
    effort: Str(8) = .{},
    version: Str(24) = .{},
    cwd: Str(1024) = .{},
    ws_dir: Str(1024) = .{},
    wt_branch: Str(128) = .{},
    lines_added: ?u64 = null,
    lines_removed: ?u64 = null,
    duration_ms: ?u64 = null,
    /// The document was not well-formed JSON (or was cut short). Fields read before the error are kept.
    malformed: bool = false,

    /// True when no field at all was extracted.
    pub fn isEmpty(self: *const Input) bool {
        return self.ctx_pct == null and self.five_pct == null and self.five_reset == null and
            self.week_pct == null and self.week_reset == null and
            !self.model_name.has() and !self.model_id.has() and !self.effort.has() and
            !self.version.has() and !self.cwd.has() and !self.ws_dir.has() and !self.wt_branch.has() and
            self.lines_added == null and self.lines_removed == null and self.duration_ms == null;
    }
};

pub const max_depth = 16;

const Error = error{Malformed};

const Scanner = struct {
    data: []const u8,
    pos: usize = 0,

    fn peek(self: *Scanner) ?u8 {
        return if (self.pos < self.data.len) self.data[self.pos] else null;
    }

    fn skipWs(self: *Scanner) void {
        while (self.pos < self.data.len) : (self.pos += 1) {
            switch (self.data[self.pos]) {
                ' ', '\t', '\n', '\r' => {},
                else => return,
            }
        }
    }

    fn expect(self: *Scanner, c: u8) Error!void {
        if (self.peek() != c) return error.Malformed;
        self.pos += 1;
    }

    /// Iterate the members of an object. `handler(ctx, scanner, key, depth)` must consume the value.
    /// If the next value is not an object it is skipped and nothing is called.
    fn object(
        self: *Scanner,
        depth: usize,
        ctx: anytype,
        comptime handler: fn (@TypeOf(ctx), *Scanner, []const u8, usize) Error!void,
    ) Error!void {
        self.skipWs();
        if (self.peek() != '{') return self.skipValue(depth);
        if (depth >= max_depth) return error.Malformed;
        self.pos += 1;
        self.skipWs();
        if (self.peek() == '}') {
            self.pos += 1;
            return;
        }
        while (true) {
            self.skipWs();
            const key = try self.rawKey();
            self.skipWs();
            try self.expect(':');
            self.skipWs();
            try handler(ctx, self, key, depth + 1);
            self.skipWs();
            const c = self.peek() orelse return error.Malformed;
            self.pos += 1;
            switch (c) {
                ',' => {},
                '}' => return,
                else => return error.Malformed,
            }
        }
    }

    /// The raw bytes of a key between its quotes. Keys we care about are plain ASCII, so a key
    /// written with escapes simply never matches.
    fn rawKey(self: *Scanner) Error![]const u8 {
        try self.expect('"');
        const start = self.pos;
        while (self.pos < self.data.len) : (self.pos += 1) {
            switch (self.data[self.pos]) {
                '"' => {
                    const key = self.data[start..self.pos];
                    self.pos += 1;
                    return key;
                },
                '\\' => {
                    self.pos += 1;
                    if (self.pos >= self.data.len) return error.Malformed;
                },
                else => {},
            }
        }
        return error.Malformed;
    }

    fn skipString(self: *Scanner) Error!void {
        try self.expect('"');
        while (self.pos < self.data.len) : (self.pos += 1) {
            switch (self.data[self.pos]) {
                '"' => {
                    self.pos += 1;
                    return;
                },
                '\\' => {
                    self.pos += 1;
                    if (self.pos >= self.data.len) return error.Malformed;
                },
                else => {},
            }
        }
        return error.Malformed;
    }

    /// Skip any JSON value. Containers are skipped by bracket counting, which is deliberately
    /// lenient about their contents but strict about nesting depth and termination.
    fn skipValue(self: *Scanner, depth: usize) Error!void {
        self.skipWs();
        const c = self.peek() orelse return error.Malformed;
        switch (c) {
            '"' => return self.skipString(),
            '{', '[' => {
                var nest: usize = 0;
                while (self.pos < self.data.len) {
                    switch (self.data[self.pos]) {
                        '"' => {
                            try self.skipString();
                            continue;
                        },
                        '{', '[' => {
                            nest += 1;
                            if (depth + nest > max_depth) return error.Malformed;
                        },
                        '}', ']' => {
                            nest -= 1;
                            if (nest == 0) {
                                self.pos += 1;
                                return;
                            }
                        },
                        else => {},
                    }
                    self.pos += 1;
                }
                return error.Malformed;
            },
            else => {
                // Number or literal: run to the next delimiter.
                const start = self.pos;
                while (self.pos < self.data.len) : (self.pos += 1) {
                    switch (self.data[self.pos]) {
                        ',', '}', ']', ' ', '\t', '\n', '\r' => break,
                        '"', '{', '[', ':' => return error.Malformed,
                        else => {},
                    }
                }
                if (self.pos == start) return error.Malformed;
            },
        }
    }

    /// A JSON number as f64, or null (value skipped) if the next value is not a number.
    fn number(self: *Scanner, depth: usize) Error!?f64 {
        self.skipWs();
        const c = self.peek() orelse return error.Malformed;
        if (c != '-' and !(c >= '0' and c <= '9')) {
            try self.skipValue(depth);
            return null;
        }
        var neg = false;
        if (c == '-') {
            neg = true;
            self.pos += 1;
        }
        // Collect up to 19 significant digits exactly as an integer, with a decimal exponent.
        // The final conversion is then a single multiplication or division of two exactly
        // representable values, which IEEE arithmetic rounds correctly.
        var mant: u64 = 0;
        var sig: u32 = 0;
        var exp10: i32 = 0;
        var digits: usize = 0;
        while (self.peek()) |d| {
            if (d < '0' or d > '9') break;
            if (sig < 19) {
                mant = mant * 10 + (d - '0');
                if (mant != 0) sig += 1;
            } else if (exp10 < 100_000) exp10 += 1;
            digits += 1;
            self.pos += 1;
        }
        if (digits == 0) return error.Malformed;
        if (self.peek() == '.') {
            self.pos += 1;
            var frac_digits: usize = 0;
            while (self.peek()) |d| {
                if (d < '0' or d > '9') break;
                if (sig < 19) {
                    mant = mant * 10 + (d - '0');
                    if (mant != 0) sig += 1;
                    if (exp10 > -100_000) exp10 -= 1;
                }
                frac_digits += 1;
                self.pos += 1;
            }
            if (frac_digits == 0) return error.Malformed;
        }
        if (self.peek() == 'e' or self.peek() == 'E') {
            self.pos += 1;
            var exp_neg = false;
            if (self.peek() == '+' or self.peek() == '-') {
                exp_neg = self.peek() == '-';
                self.pos += 1;
            }
            var exp: i32 = 0;
            var exp_digits: usize = 0;
            while (self.peek()) |d| {
                if (d < '0' or d > '9') break;
                if (exp < 100_000) exp = exp * 10 + (d - '0');
                exp_digits += 1;
                self.pos += 1;
            }
            if (exp_digits == 0) return error.Malformed;
            exp10 += if (exp_neg) -exp else exp;
        }
        const value = scaleDecimal(mant, exp10);
        // A number must be followed by a delimiter or the end of input.
        if (self.peek()) |d| switch (d) {
            ',', '}', ']', ' ', '\t', '\n', '\r' => {},
            else => return error.Malformed,
        };
        return if (neg) -value else value;
    }

    /// Decode a JSON string into `dst`, cutting on a UTF-8 boundary when it is full.
    /// If the next value is not a string it is skipped and `dst` is left cleared.
    fn string(self: *Scanner, depth: usize, dst: anytype) Error!void {
        dst.clear();
        self.skipWs();
        if (self.peek() != '"') return self.skipValue(depth);
        self.pos += 1;
        var full = false;
        while (true) {
            const c = self.peek() orelse return error.Malformed;
            self.pos += 1;
            switch (c) {
                '"' => {
                    dst.present = true;
                    dst.truncated = full;
                    return;
                },
                '\\' => {
                    const e = self.peek() orelse return error.Malformed;
                    self.pos += 1;
                    var one: [1]u8 = undefined;
                    switch (e) {
                        '"', '\\', '/' => one[0] = e,
                        'b' => one[0] = 0x08,
                        'f' => one[0] = 0x0C,
                        'n' => one[0] = '\n',
                        'r' => one[0] = '\r',
                        't' => one[0] = '\t',
                        'u' => {
                            const cp = try self.unicodeEscape();
                            var enc: [4]u8 = undefined;
                            const n = encodeUtf8(cp, &enc);
                            if (!full and !dst.append(enc[0..n])) full = true;
                            continue;
                        },
                        else => return error.Malformed,
                    }
                    if (!full and !dst.append(&one)) full = true;
                },
                else => {
                    // Copy one whole UTF-8 sequence (or a single stray byte; output sanitising deals with it).
                    const start = self.pos - 1;
                    const want = utf8Len(c);
                    var end = start + 1;
                    while (end < self.data.len and end - start < want and (self.data[end] & 0xC0) == 0x80) end += 1;
                    self.pos = end;
                    if (!full and !dst.append(self.data[start..end])) full = true;
                },
            }
        }
    }

    fn hex4(self: *Scanner) Error!u21 {
        if (self.data.len - self.pos < 4) return error.Malformed;
        var v: u21 = 0;
        for (self.data[self.pos..][0..4]) |h| {
            const d: u21 = switch (h) {
                '0'...'9' => h - '0',
                'a'...'f' => h - 'a' + 10,
                'A'...'F' => h - 'A' + 10,
                else => return error.Malformed,
            };
            v = v * 16 + d;
        }
        self.pos += 4;
        return v;
    }

    /// The code point of a \uXXXX escape (the "\u" is already consumed), joining surrogate pairs.
    /// A lone surrogate becomes U+FFFD.
    fn unicodeEscape(self: *Scanner) Error!u21 {
        const hi = try self.hex4();
        if (hi >= 0xD800 and hi <= 0xDBFF) {
            if (self.data.len - self.pos >= 6 and self.data[self.pos] == '\\' and self.data[self.pos + 1] == 'u') {
                const save = self.pos;
                self.pos += 2;
                const lo = try self.hex4();
                if (lo >= 0xDC00 and lo <= 0xDFFF) {
                    return 0x10000 + ((hi - 0xD800) << 10) + (lo - 0xDC00);
                }
                self.pos = save;
            }
            return 0xFFFD;
        }
        if (hi >= 0xDC00 and hi <= 0xDFFF) return 0xFFFD;
        return hi;
    }
};

const exact_pow10 = [_]f64{
    1e0,  1e1,  1e2,  1e3,  1e4,  1e5,  1e6,  1e7,  1e8,  1e9,  1e10, 1e11,
    1e12, 1e13, 1e14, 1e15, 1e16, 1e17, 1e18, 1e19, 1e20, 1e21, 1e22,
};

/// mant * 10^exp10 as f64. Exact (correctly rounded) whenever the mantissa is below 2^53 and
/// |exp10| <= 22, which covers every count, percentage and timestamp this program reads.
/// Outside that range the result is approximate, and far outside it is 0 or infinity.
fn scaleDecimal(mant: u64, exp10: i32) f64 {
    var x: f64 = @floatFromInt(mant);
    if (mant == 0) return 0;
    var e = exp10;
    if (e > 400) return std.math.inf(f64);
    if (e < -400) return 0;
    while (e > 22) : (e -= 22) x *= 1e22;
    while (e < -22) : (e += 22) x /= 1e22;
    return if (e >= 0) x * exact_pow10[@intCast(e)] else x / exact_pow10[@intCast(-e)];
}

fn utf8Len(lead: u8) usize {
    if (lead < 0x80) return 1;
    if (lead & 0xE0 == 0xC0) return 2;
    if (lead & 0xF0 == 0xE0) return 3;
    if (lead & 0xF8 == 0xF0) return 4;
    return 1;
}

pub fn encodeUtf8(cp: u21, out: *[4]u8) usize {
    if (cp < 0x80) {
        out[0] = @intCast(cp);
        return 1;
    } else if (cp < 0x800) {
        out[0] = @intCast(0xC0 | (cp >> 6));
        out[1] = @intCast(0x80 | (cp & 0x3F));
        return 2;
    } else if (cp < 0x10000) {
        out[0] = @intCast(0xE0 | (cp >> 12));
        out[1] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        out[2] = @intCast(0x80 | (cp & 0x3F));
        return 3;
    } else {
        out[0] = @intCast(0xF0 | (cp >> 18));
        out[1] = @intCast(0x80 | ((cp >> 12) & 0x3F));
        out[2] = @intCast(0x80 | ((cp >> 6) & 0x3F));
        out[3] = @intCast(0x80 | (cp & 0x3F));
        return 4;
    }
}

fn eql(a: []const u8, comptime b: []const u8) bool {
    return std.mem.eql(u8, a, b);
}

/// Percentage: rounded, clamped to 0..100; negative or non-finite counts as missing.
pub fn toPct(v: ?f64) ?u8 {
    const x = v orelse return null;
    if (!(x >= 0) or !std.math.isFinite(x)) return null; // also rejects NaN
    if (x >= 100) return 100;
    return @intFromFloat(@floor(x + 0.5));
}

/// Counts and timestamps are rounded to the nearest integer (PLAN.md 6.1).
pub fn toCount(v: ?f64) ?u64 {
    const x = v orelse return null;
    if (!(x >= 0) or x > 1e15) return null;
    return @intFromFloat(@floor(x + 0.5));
}

pub fn toEpoch(v: ?f64) ?i64 {
    const x = v orelse return null;
    if (!(x > 0) or x > 1e12) return null;
    return @intFromFloat(@floor(x + 0.5));
}

const Window = struct { pct: *?u8, reset: *?i64 };

fn onWindow(w: Window, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "used_percentage")) {
        w.pct.* = toPct(try s.number(depth));
    } else if (eql(key, "resets_at")) {
        w.reset.* = toEpoch(try s.number(depth));
    } else try s.skipValue(depth);
}

fn window(s: *Scanner, depth: usize, pct: *?u8, reset: *?i64) Error!void {
    // Last occurrence wins, including when it is null or the wrong type.
    pct.* = null;
    reset.* = null;
    try s.object(depth, Window{ .pct = pct, .reset = reset }, onWindow);
}

fn onRateLimits(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "five_hour")) {
        try window(s, depth, &in.five_pct, &in.five_reset);
    } else if (eql(key, "seven_day")) {
        try window(s, depth, &in.week_pct, &in.week_reset);
    } else try s.skipValue(depth);
}

fn onContext(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "used_percentage")) {
        in.ctx_pct = toPct(try s.number(depth));
    } else try s.skipValue(depth);
}

fn onModel(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "display_name")) {
        try s.string(depth, &in.model_name);
    } else if (eql(key, "id")) {
        try s.string(depth, &in.model_id);
    } else try s.skipValue(depth);
}

fn onEffort(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "level")) {
        try s.string(depth, &in.effort);
    } else try s.skipValue(depth);
}

fn onWorkspace(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "current_dir")) {
        try s.string(depth, &in.ws_dir);
    } else try s.skipValue(depth);
}

fn onWorktree(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "branch")) {
        try s.string(depth, &in.wt_branch);
    } else try s.skipValue(depth);
}

fn onCost(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "total_lines_added")) {
        in.lines_added = toCount(try s.number(depth));
    } else if (eql(key, "total_lines_removed")) {
        in.lines_removed = toCount(try s.number(depth));
    } else if (eql(key, "total_duration_ms")) {
        in.duration_ms = toCount(try s.number(depth));
    } else try s.skipValue(depth);
}

fn onRoot(in: *Input, s: *Scanner, key: []const u8, depth: usize) Error!void {
    if (eql(key, "cwd")) {
        try s.string(depth, &in.cwd);
    } else if (eql(key, "version")) {
        try s.string(depth, &in.version);
    } else if (eql(key, "model")) {
        in.model_name.clear();
        in.model_id.clear();
        try s.object(depth, in, onModel);
    } else if (eql(key, "effort")) {
        in.effort.clear();
        try s.object(depth, in, onEffort);
    } else if (eql(key, "workspace")) {
        in.ws_dir.clear();
        try s.object(depth, in, onWorkspace);
    } else if (eql(key, "worktree")) {
        in.wt_branch.clear();
        try s.object(depth, in, onWorktree);
    } else if (eql(key, "cost")) {
        in.lines_added = null;
        in.lines_removed = null;
        in.duration_ms = null;
        try s.object(depth, in, onCost);
    } else if (eql(key, "context_window")) {
        in.ctx_pct = null;
        try s.object(depth, in, onContext);
    } else if (eql(key, "rate_limits")) {
        in.five_pct = null;
        in.five_reset = null;
        in.week_pct = null;
        in.week_reset = null;
        try s.object(depth, in, onRateLimits);
    } else try s.skipValue(depth);
}

/// Scan a statusline payload. Never fails: problems are reported through `Input.malformed`.
pub fn scan(data: []const u8, in: *Input) void {
    in.* = .{};
    var s = Scanner{ .data = data };
    if (data.len >= 3 and data[0] == 0xEF and data[1] == 0xBB and data[2] == 0xBF) s.pos = 3;
    s.skipWs();
    if (s.peek() != '{') {
        in.malformed = true;
        return;
    }
    s.object(0, in, onRoot) catch {
        in.malformed = true;
        return;
    };
    s.skipWs();
    if (s.pos != data.len) in.malformed = true;
}

// ---------------------------------------------------------------------------------------------

const testing = std.testing;

fn scanned(data: []const u8) Input {
    var in: Input = undefined;
    scan(data, &in);
    return in;
}

test "extracts every consumed path" {
    const in = scanned(
        \\{"cwd":"C:\\a\\b","version":"2.1.336","model":{"id":"m-1","display_name":"Fable 5.2"},
        \\ "effort":{"level":"medium"},"workspace":{"current_dir":"C:\\ws","added_dirs":["x",{"y":[1,2]}]},
        \\ "worktree":{"branch":"feat/x"},"cost":{"total_lines_added":321,"total_lines_removed":50,"total_duration_ms":3293507},
        \\ "context_window":{"used_percentage":12,"current_usage":null},
        \\ "rate_limits":{"five_hour":{"used_percentage":7,"resets_at":1796355000},"seven_day":{"used_percentage":5.4,"resets_at":1.796868e9},"other":{"used_percentage":99}}}
    );
    try testing.expect(!in.malformed);
    try testing.expectEqualStrings("C:\\a\\b", in.cwd.slice());
    try testing.expectEqualStrings("2.1.336", in.version.slice());
    try testing.expectEqualStrings("m-1", in.model_id.slice());
    try testing.expectEqualStrings("Fable 5.2", in.model_name.slice());
    try testing.expectEqualStrings("medium", in.effort.slice());
    try testing.expectEqualStrings("C:\\ws", in.ws_dir.slice());
    try testing.expectEqualStrings("feat/x", in.wt_branch.slice());
    try testing.expectEqual(@as(?u64, 321), in.lines_added);
    try testing.expectEqual(@as(?u64, 50), in.lines_removed);
    try testing.expectEqual(@as(?u64, 3293507), in.duration_ms);
    try testing.expectEqual(@as(?u8, 12), in.ctx_pct);
    try testing.expectEqual(@as(?u8, 7), in.five_pct);
    try testing.expectEqual(@as(?i64, 1796355000), in.five_reset);
    try testing.expectEqual(@as(?u8, 5), in.week_pct);
    try testing.expectEqual(@as(?i64, 1796868000), in.week_reset);
}

test "null, absent and wrong type are all missing, never zero" {
    const in = scanned(
        \\{"context_window":{"used_percentage":null},"rate_limits":{"five_hour":{"used_percentage":"7","resets_at":null},"seven_day":null},
        \\ "model":"Opus","cwd":7,"cost":{"total_lines_added":true}}
    );
    try testing.expect(!in.malformed);
    try testing.expectEqual(@as(?u8, null), in.ctx_pct);
    try testing.expectEqual(@as(?u8, null), in.five_pct);
    try testing.expectEqual(@as(?i64, null), in.five_reset);
    try testing.expectEqual(@as(?u8, null), in.week_pct);
    try testing.expect(!in.model_name.has());
    try testing.expect(!in.cwd.has());
    try testing.expectEqual(@as(?u64, null), in.lines_added);
    try testing.expect(in.isEmpty());
}

test "leaf names are matched by path, not globally" {
    const in = scanned(
        \\{"used_percentage":90,"prompt_cache":{"used_percentage":80,"resets_at":5},"context_window":{"used_percentage":10}}
    );
    try testing.expectEqual(@as(?u8, 10), in.ctx_pct);
    try testing.expectEqual(@as(?u8, null), in.five_pct);
}

test "last duplicate key wins" {
    var in = scanned(
        \\{"version":"1","version":"2","context_window":{"used_percentage":10},"context_window":{"used_percentage":20}}
    );
    try testing.expectEqualStrings("2", in.version.slice());
    try testing.expectEqual(@as(?u8, 20), in.ctx_pct);
    in = scanned(
        \\{"context_window":{"used_percentage":10},"context_window":null,"version":"1","version":null}
    );
    try testing.expectEqual(@as(?u8, null), in.ctx_pct);
    try testing.expect(!in.version.has());
}

test "percentages are rounded and clamped; negatives are missing" {
    try testing.expectEqual(@as(?u8, 24), scanned("{\"context_window\":{\"used_percentage\":23.5}}").ctx_pct);
    try testing.expectEqual(@as(?u8, 23), scanned("{\"context_window\":{\"used_percentage\":23.49}}").ctx_pct);
    try testing.expectEqual(@as(?u8, 100), scanned("{\"context_window\":{\"used_percentage\":250}}").ctx_pct);
    try testing.expectEqual(@as(?u8, 100), scanned("{\"context_window\":{\"used_percentage\":1e300}}").ctx_pct);
    // Overflows to infinity: non-finite counts as missing.
    try testing.expectEqual(@as(?u8, null), scanned("{\"context_window\":{\"used_percentage\":1e999}}").ctx_pct);
    try testing.expectEqual(@as(?i64, 1796868000), scanned("{\"rate_limits\":{\"seven_day\":{\"resets_at\":1.796868e9}}}").week_reset);
    try testing.expectEqual(@as(?i64, 1796868000), scanned("{\"rate_limits\":{\"seven_day\":{\"resets_at\":17968680000e-1}}}").week_reset);
    try testing.expectEqual(@as(?i64, 1796340266), scanned("{\"rate_limits\":{\"seven_day\":{\"resets_at\":1.796340266e9}}}").week_reset);
    try testing.expectEqual(@as(?u64, 1001), scanned("{\"cost\":{\"total_lines_added\":1.001e3}}").lines_added);
    try testing.expectEqual(@as(?u64, 12), scanned("{\"cost\":{\"total_lines_added\":0.0000000000000000000012e22}}").lines_added);
    try testing.expectEqual(@as(?u64, 5), scanned("{\"cost\":{\"total_lines_added\":50000000000000000000000000000000e-31}}").lines_added);
    try testing.expectEqual(@as(?u64, 0), scanned("{\"cost\":{\"total_lines_added\":1e-999999999}}").lines_added);
    try testing.expectEqual(@as(?u64, null), scanned("{\"cost\":{\"total_lines_added\":1e999999999}}").lines_added);
    try testing.expectEqual(@as(?u64, 0), scanned("{\"cost\":{\"total_lines_added\":-0}}").lines_added);
    for ([_][]const u8{ "-", "1e", "1e+", "1.", ".5", "1.5.2", "01x", "--1", "+1" }) |bad| {
        var buf: [64]u8 = undefined;
        const doc = std.fmt.bufPrint(&buf, "{{\"context_window\":{{\"used_percentage\":{s}}}}}", .{bad}) catch unreachable;
        const in = scanned(doc);
        try testing.expectEqual(@as(?u8, null), in.ctx_pct);
    }
    try testing.expectEqual(@as(?u8, null), scanned("{\"context_window\":{\"used_percentage\":-1}}").ctx_pct);
    try testing.expectEqual(@as(?u8, 0), scanned("{\"context_window\":{\"used_percentage\":0}}").ctx_pct);
    try testing.expectEqual(@as(?u8, 5), scanned("{\"context_window\":{\"used_percentage\":0.5E1}}").ctx_pct);
}

test "string escapes including surrogate pairs" {
    var in = scanned("{\"cwd\":\"a\\\"b\\\\c\\/d\\n\\t\\u00e9\\ud83d\\ude00\\ud83dx\\udc00\"}");
    try testing.expect(!in.malformed);
    try testing.expectEqualStrings("a\"b\\c/d\n\t\u{e9}\u{1F600}\u{FFFD}x\u{FFFD}", in.cwd.slice());
    in = scanned("{\"cwd\":\"bad\\q\"}");
    try testing.expect(in.malformed);
    in = scanned("{\"cwd\":\"bad\\u12g4\"}");
    try testing.expect(in.malformed);
}

test "a cut string is marked as truncated" {
    var in = scanned("{\"effort\":{\"level\":\"12345678\"}}");
    try testing.expect(in.effort.present and !in.effort.truncated);
    in = scanned("{\"effort\":{\"level\":\"123456789\"}}");
    try testing.expect(in.effort.present and in.effort.truncated);
    try testing.expectEqualStrings("12345678", in.effort.slice());
}

test "long strings are cut on a UTF-8 boundary" {
    // effort holds 8 bytes: seven ASCII bytes then a two-byte character that does not fit.
    var in = scanned("{\"effort\":{\"level\":\"abcdefg\u{e9}zz\"}}");
    try testing.expect(!in.malformed);
    try testing.expectEqualStrings("abcdefg", in.effort.slice());
    in = scanned("{\"effort\":{\"level\":\"abcdefg\\u00e9zz\"}}");
    try testing.expectEqualStrings("abcdefg", in.effort.slice());
}

test "malformed input keeps what was read" {
    var in = scanned("{\"version\":\"2.1\",\"model\":{\"display_name\":\"Opus\"},\"cwd\":\"C:\\\\x");
    try testing.expect(in.malformed);
    try testing.expectEqualStrings("2.1", in.version.slice());
    try testing.expectEqualStrings("Opus", in.model_name.slice());
    try testing.expect(!in.cwd.has());

    in = scanned("");
    try testing.expect(in.malformed and in.isEmpty());
    in = scanned("[1,2]");
    try testing.expect(in.malformed and in.isEmpty());
    in = scanned("{\"version\":\"1\"} trailing");
    try testing.expect(in.malformed);
    try testing.expectEqualStrings("1", in.version.slice());
}

test "byte-order mark and whitespace are tolerated" {
    const in = scanned("\xEF\xBB\xBF \r\n{ \"version\" : \"9\" }\n");
    try testing.expect(!in.malformed);
    try testing.expectEqualStrings("9", in.version.slice());
}

test "nesting beyond the limit is malformed" {
    const deep_ok = "{\"a\":" ++ "[[[[[[[[[[[[[[[" ++ "]]]]]]]]]]]]]]]" ++ ",\"version\":\"1\"}";
    var in = scanned(deep_ok);
    try testing.expect(!in.malformed);
    try testing.expectEqualStrings("1", in.version.slice());
    const too_deep = "{\"a\":" ++ "[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[[" ++ "]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]]" ++ ",\"version\":\"1\"}";
    in = scanned(too_deep);
    try testing.expect(in.malformed);
}
