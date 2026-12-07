//! Golden cases: one per display state in PLAN.md 6.4, plus layout, colour and width variants.
//! Expected output lives in tests/golden/<name>.txt and is regenerated with tools/golden.py.
const std = @import("std");
const scan = @import("../src/scan.zig");
const render = @import("../src/render.zig");

pub const Case = struct {
    name: []const u8,
    input: []const u8,
    opt: render.Options = .{},
    env: render.Env,
};

/// A moment inside both windows of the captured fixtures (3h53m and 6d2h before their resets).
const t0: i64 = 1796341000;

const win = render.Env{ .now = t0, .columns = 200, .no_color = true, .home = "C:\\Users\\user", .windows = true };
const win_git = render.Env{ .now = t0, .columns = 200, .no_color = true, .home = "C:\\Users\\user", .branch = "main", .windows = true };
const lin = render.Env{ .now = t0, .columns = 200, .no_color = true, .home = "/home/user", .branch = "main", .windows = false };

fn withCols(e: render.Env, cols: u32) render.Env {
    var x = e;
    x.columns = cols;
    return x;
}

fn coloured(e: render.Env) render.Env {
    var x = e;
    x.no_color = false;
    return x;
}

fn withBranch(e: render.Env, branch: []const u8) render.Env {
    var x = e;
    x.branch = branch;
    return x;
}

const f01 = @embedFile("../fixtures/01-plain-rl-ctx-prompted-cache.json");
const f02 = @embedFile("../fixtures/02-plain-rl-ctx-prompted-cache-subdir.json");
const f03 = @embedFile("../fixtures/03-plain-no-rl-ctx-null.json");
const f04 = @embedFile("../fixtures/04-plain-rl-ctx-null.json");
const f05 = @embedFile("../fixtures/05-plain-rl-ctx-null-prompted.json");
const f06 = @embedFile("../fixtures/06-plain-rl-ctx-prompted-cache.json");
const f07 = @embedFile("../fixtures/07-plain-no-rl-ctx.json");
const f09 = @embedFile("../fixtures/09-worktree-no-rl-ctx-null.json");
const f11 = @embedFile("../fixtures/11-worktree-rl-ctx-null.json");

const busy =
    \\{"cwd":"/home/user/src/app","version":"2.1.336","model":{"id":"claude-fable-5-2","display_name":"Fable 5.2"},
    \\"effort":{"level":"high"},"cost":{"total_lines_added":1204,"total_lines_removed":377,"total_duration_ms":7260000},
    \\"context_window":{"used_percentage":83},
    \\"rate_limits":{"five_hour":{"used_percentage":91,"resets_at":1796350000},"seven_day":{"used_percentage":64,"resets_at":1796700000}}}
;

/// Light usage: green percentages, a 5h pace marker in the yellow range (26% used, 20% elapsed)
/// and a green 7d marker behind an even burn (12% used, 13% elapsed: -1).
const calm =
    \\{"cwd":"/home/user/src/app","version":"2.1.336","model":{"display_name":"Fable 5.2"},
    \\"context_window":{"used_percentage":31},
    \\"rate_limits":{"five_hour":{"used_percentage":26,"resets_at":1796355400},"seven_day":{"used_percentage":12,"resets_at":1796868000}}}
;

/// Context and weekly percentages at chosen values, and both windows resetting a chosen number of
/// seconds after t0. Used to pin the colour boundaries (49/50, 79/80), the pace boundaries
/// (4/5 and 19/20 points ahead) and the 60-second tolerance on a reset time beyond its window.
fn thresholds(comptime ctx: u8, comptime week: u8, comptime five_in: i64, comptime week_in: i64) []const u8 {
    return std.fmt.comptimePrint(
        "{{\"context_window\":{{\"used_percentage\":{d}}},\"rate_limits\":{{\"five_hour\":{{\"used_percentage\":{d},\"resets_at\":{d}}},\"seven_day\":{{\"used_percentage\":{d},\"resets_at\":{d}}}}}}}",
        .{ ctx, ctx + 19, t0 + five_in, week, t0 + week_in },
    );
}

/// The busy session with the filesystem root as its working directory. At 90 columns the line
/// is past the step that shortens the cwd to its last component, and a root has none.
const busy_at_root =
    \\{"cwd":"/","version":"2.1.336","model":{"id":"claude-fable-5-2","display_name":"Fable 5.2"},
    \\"effort":{"level":"high"},"cost":{"total_lines_added":1204,"total_lines_removed":377,"total_duration_ms":7260000},
    \\"context_window":{"used_percentage":83},
    \\"rate_limits":{"five_hour":{"used_percentage":91,"resets_at":1796350000},"seven_day":{"used_percentage":64,"resets_at":1796700000}}}
;

pub const cases = [_]Case{
    // --- states from PLAN.md 6.4 ---
    .{ .name = "state-session-start", .input = f03, .env = win_git },
    .{ .name = "state-session-start-not-in-git-repo", .input = f03, .env = win },
    .{ .name = "state-session-start-worktree", .input = f09, .env = withBranch(win, "feature/example-topic") },
    .{ .name = "state-usage-null-context", .input = f04, .env = win_git },
    .{ .name = "state-usage-null-context-prompt-sent", .input = f05, .env = win_git },
    .{ .name = "state-usage-null-context-worktree", .input = f11, .env = withBranch(win, "team/release-42/1234_ExampleLongBranchName") },
    .{ .name = "state-steady", .input = f01, .env = win_git },
    .{ .name = "state-steady-subdir", .input = f02, .env = win_git },
    .{ .name = "state-steady-after-first-response", .input = f06, .env = win_git },
    .{ .name = "state-resumed-no-usage", .input = f07, .env = win_git },
    .{ .name = "state-not-in-git-repo", .input = f01, .env = win },
    .{
        .name = "state-one-window-missing",
        .input = "{\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":20},\"rate_limits\":{\"seven_day\":{\"used_percentage\":33,\"resets_at\":1796868000}}}",
        .env = lin,
    },
    .{
        .name = "state-reset-missing",
        .input = "{\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":20},\"rate_limits\":{\"five_hour\":{\"used_percentage\":70},\"seven_day\":{\"used_percentage\":33,\"resets_at\":null}}}",
        .env = lin,
    },
    .{
        .name = "state-reset-in-the-past",
        .input = "{\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":20},\"rate_limits\":{\"five_hour\":{\"used_percentage\":70,\"resets_at\":1796340999},\"seven_day\":{\"used_percentage\":33,\"resets_at\":1}}}",
        .env = lin,
    },
    .{
        .name = "state-reset-implausible",
        .input = "{\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":20},\"rate_limits\":{\"five_hour\":{\"used_percentage\":70,\"resets_at\":1796400000},\"seven_day\":{\"used_percentage\":33,\"resets_at\":1799999999}}}",
        .env = lin,
    },
    .{
        .name = "state-api-key-account",
        .input = "{\"cwd\":\"/home/user/src/app\",\"version\":\"2.1.336\",\"model\":{\"display_name\":\"Sonnet 5.5\"},\"cost\":{\"total_lines_added\":12,\"total_lines_removed\":0,\"total_duration_ms\":600000},\"context_window\":{\"used_percentage\":47}}",
        .env = lin,
    },
    .{ .name = "state-malformed-empty", .input = "", .env = withBranch(lin, "") },
    .{ .name = "state-malformed-not-json", .input = "<html>502 Bad Gateway</html>", .env = withBranch(lin, "") },
    .{ .name = "state-malformed-empty-in-git-repo", .input = "", .env = lin },
    .{ .name = "state-malformed-truncated", .input = f01[0 .. f01.len / 2], .env = win_git },
    .{ .name = "state-malformed-empty-width-14", .input = "", .env = withCols(withBranch(lin, ""), 14) },
    .{ .name = "state-bad-flag-and-malformed-width-14", .input = "", .opt = .{ .bad_flag = true }, .env = withCols(withBranch(lin, ""), 14) },
    .{ .name = "state-bad-flag-and-malformed-width-20-color", .input = "", .opt = .{ .bad_flag = true }, .env = coloured(withCols(withBranch(lin, ""), 20)) },
    .{ .name = "state-bad-flag", .input = f01, .opt = .{ .bad_flag = true }, .env = win_git },
    .{ .name = "state-bad-flag-and-malformed", .input = "", .opt = .{ .bad_flag = true }, .env = withBranch(lin, "") },

    // The line shown when the branch comes from a linked worktree's .git file. tools/e2e.py compares
    // the real program's output, after it has read such a file from disk, against this golden.
    .{
        .name = "state-linked-worktree-branch-read",
        .input = "{\"cwd\":\"/w/tree\",\"model\":{\"display_name\":\"M\"}}",
        .opt = .{ .segments = (1 << @intFromEnum(render.Seg.model)) | (1 << @intFromEnum(render.Seg.branch)) },
        .env = withBranch(lin, "topic"),
    },

    // --- pace and thresholds ---
    .{ .name = "calm-linux-color16", .input = calm, .env = coloured(lin) },
    .{ .name = "thresholds-below", .input = thresholds(49, 79, 6480, 241920), .env = coloured(lin) },
    .{ .name = "thresholds-at", .input = thresholds(50, 80, 6480, 241920), .env = coloured(lin) },
    .{ .name = "reset-just-beyond-window", .input = thresholds(10, 10, 18030, 604860), .env = lin },
    .{ .name = "reset-too-far-beyond-window", .input = thresholds(10, 10, 18061, 604861), .env = lin },

    // --- field fallbacks (6.1) ---
    .{
        .name = "fallback-model-id-and-workspace-dir",
        .input = "{\"model\":{\"id\":\"claude-fable-5-2\"},\"workspace\":{\"current_dir\":\"/home/user/src/app\"},\"context_window\":{\"used_percentage\":5}}",
        .env = lin,
    },
    .{
        .name = "lines-added-only",
        .input = "{\"cwd\":\"/srv\",\"model\":{\"display_name\":\"Opus\"},\"cost\":{\"total_lines_added\":7},\"context_window\":{\"used_percentage\":5}}",
        .env = lin,
    },
    .{
        .name = "lines-removed-only",
        .input = "{\"cwd\":\"/srv\",\"model\":{\"display_name\":\"Opus\"},\"cost\":{\"total_lines_removed\":7},\"context_window\":{\"used_percentage\":5}}",
        .env = lin,
    },
    .{
        .name = "branch-without-cwd",
        .input = "{\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":5}}",
        .env = lin,
    },
    .{
        .name = "markers-survive-narrow-width",
        .input = "{\"cwd\":\"/srv\",\"context_window\":{\"used_percentage\":100},\"rate_limits\":{\"five_hour\":{\"used_percentage\":100},\"seven_day\":{\"used_percentage\":100}}} trailing",
        .opt = .{ .bad_flag = true },
        .env = withCols(lin, 40),
    },
    .{
        .name = "lines-absent",
        .input = "{\"model\":{\"display_name\":\"Opus\"},\"cost\":{\"total_duration_ms\":120000},\"context_window\":{\"used_percentage\":5}}",
        .env = lin,
    },
    .{
        .name = "long-cwd",
        .input = "{\"cwd\":\"/home/user/a-rather-long-directory-name/deeply-nested-directory/final-component\",\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":5}}",
        .env = lin,
    },
    .{
        .name = "root-cwd-shortened",
        .input = busy_at_root,
        .env = withCols(lin, 90),
    },
    .{
        .name = "effort-not-shown-without-model",
        .input = "{\"effort\":{\"level\":\"high\"},\"cwd\":\"/\",\"context_window\":{\"used_percentage\":5}}",
        .env = withCols(lin, 44),
    },
    .{ .name = "busy-linux", .input = busy, .env = lin },
    .{ .name = "busy-linux-color16", .input = busy, .env = coloured(lin) },
    .{ .name = "busy-linux-color256", .input = busy, .opt = .{ .color = .c256 }, .env = coloured(lin) },
    .{ .name = "busy-linux-truecolor", .input = busy, .opt = .{ .color = .truecolor }, .env = coloured(lin) },
    .{ .name = "busy-linux-color-flag-none", .input = busy, .opt = .{ .color = .none }, .env = coloured(lin) },

    // --- widths (truncation order) ---
    .{ .name = "width-120", .input = busy, .env = withCols(lin, 120) },
    .{ .name = "width-100", .input = busy, .env = withCols(lin, 100) },
    .{ .name = "width-80", .input = busy, .env = withCols(lin, 80) },
    .{ .name = "width-70", .input = busy, .env = withCols(lin, 70) },
    .{ .name = "width-60", .input = busy, .env = withCols(lin, 60) },
    .{ .name = "width-50", .input = busy, .env = withCols(lin, 50) },
    .{ .name = "width-42", .input = busy, .env = withCols(lin, 42) },
    .{ .name = "width-41", .input = busy, .env = withCols(lin, 41) },
    .{ .name = "width-40", .input = busy, .env = withCols(lin, 40) },
    .{ .name = "width-30", .input = busy, .env = withCols(lin, 30) },
    .{ .name = "width-27", .input = busy, .env = withCols(lin, 27) },
    .{ .name = "width-26", .input = busy, .env = withCols(lin, 26) },
    .{ .name = "width-24", .input = busy, .env = withCols(lin, 24) },
    .{ .name = "width-15", .input = busy, .env = withCols(lin, 15) },
    .{ .name = "width-14", .input = busy, .env = withCols(lin, 14) },
    .{ .name = "width-unset", .input = busy, .env = .{ .now = t0, .columns = null, .no_color = true, .home = "/home/user", .branch = "main", .windows = false } },
    .{ .name = "width-76", .input = busy, .env = withCols(lin, 76) },
    .{ .name = "width-76-padding-2", .input = busy, .opt = .{ .padding = 2 }, .env = withCols(lin, 76) },

    // --- layout and flags ---
    .{ .name = "two-lines", .input = busy, .opt = .{ .lines = 2 }, .env = lin },
    .{ .name = "two-lines-width-60", .input = busy, .opt = .{ .lines = 2 }, .env = withCols(lin, 60) },
    .{ .name = "two-lines-session-start", .input = f03, .opt = .{ .lines = 2 }, .env = win_git },
    .{ .name = "ascii", .input = busy, .opt = .{ .ascii = true }, .env = lin },
    .{ .name = "bar-16", .input = busy, .opt = .{ .bar = 16 }, .env = lin },
    .{ .name = "bar-0", .input = busy, .opt = .{ .bar = 0 }, .env = lin },
    .{ .name = "long-branch", .input = busy, .env = withBranch(lin, "team/release-42/1234_ExampleLongBranchName-with-an-even-longer-tail") },
    .{ .name = "long-branch-width-110", .input = busy, .env = withCols(withBranch(lin, "team/release-42/1234_ExampleLongBranchName"), 110) },
    .{ .name = "segments-usage-only", .input = busy, .opt = .{ .segments = 0b111 }, .env = lin },
    .{
        .name = "profile",
        .input = busy,
        .env = .{ .now = t0, .columns = 200, .no_color = true, .home = "/home/user", .config_dir = "/home/user/.claude-work", .branch = "main", .windows = false },
    },
    .{
        .name = "wide-characters",
        .input = "{\"cwd\":\"/home/user/\\u9879\\u76ee/\\u30c6\\u30b9\\u30c8\",\"model\":{\"display_name\":\"Opus\"},\"context_window\":{\"used_percentage\":5}}",
        .env = withBranch(lin, "\u{6a5f}\u{80fd}/\u{1F600}"),
    },
    .{
        .name = "hostile-strings",
        .input = "{\"cwd\":\"/tmp/a\\u001b[31mb\\u009b2Jc\\u0007\",\"model\":{\"display_name\":\"M\\u001b]8;;http://x\\u001b\\\\odel\"},\"version\":\"1\\n2\",\"context_window\":{\"used_percentage\":5}}",
        .env = withBranch(lin, "ma\x1b]52;c;AAAA\x07in\u{202E}x"),
    },
};

pub fn run(case: Case, storage: *[render.out_cap]u8) []const u8 {
    var in: scan.Input = undefined;
    scan.scan(case.input, &in);
    return render.render(&in, case.opt, case.env, storage);
}

fn expected(comptime name: []const u8) []const u8 {
    return @embedFile("golden/" ++ name ++ ".txt");
}

test "golden output for every case" {
    var failed: usize = 0;
    inline for (cases) |case| {
        var storage: [render.out_cap]u8 = undefined;
        const actual = run(case, &storage);
        std.testing.expectEqualStrings(expected(case.name), actual) catch {
            std.debug.print("golden mismatch: {s}\n", .{case.name});
            failed += 1;
        };
    }
    try std.testing.expectEqual(@as(usize, 0), failed);
}

test "golden: the internal panic line" {
    // Not a rendered case: the panic handler prints this constant. tools/e2e.py compares the output
    // of a real failed safety check against the same file.
    try std.testing.expectEqualStrings(@embedFile("golden/state-internal-panic.txt"), render.fallback_panic);
}

test "case names are unique" {
    for (cases, 0..) |a, i| {
        for (cases[i + 1 ..]) |b| try std.testing.expect(!std.mem.eql(u8, a.name, b.name));
    }
}
