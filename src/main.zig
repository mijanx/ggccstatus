//! ggccstatus: a status line for Claude Code. Reads the statusline JSON on stdin, writes one line.
//! README.md describes the behaviour. Wiring only: everything testable lives in the pure modules.
const std = @import("std");
const os = @import("os.zig");
const scan = @import("scan.zig");
const render = @import("render.zig");
const flags = @import("flags.zig");
const git = @import("git.zig");

pub const version = "1.1.0";

pub const panic = @import("panic.zig");

// Linux uses std's startup code. Its crash handlers would print to stderr and abort with a
// non-zero status, so they are switched off.
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .signal_stack_size = null };

/// The test-hooks build (src/main_testhooks.zig) honours GGCC_TEST_NOW and GGCC_TEST_PANIC.
const test_hooks = @hasDecl(@import("root"), "ggcc_test_hooks");

/// Deliberately indexes past the end of a one-element slice with an index only known at run time.
fn tripSafetyCheck(n: usize) u8 {
    var cell = [_]u8{0};
    const s: []u8 = &cell;
    return s[n];
}

const stdin_cap = 64 * 1024;

fn parseInt(s: []const u8) ?i64 {
    if (s.len == 0 or s.len > 18) return null;
    var v: i64 = 0;
    for (s) |ch| {
        if (ch < '0' or ch > '9') return null;
        v = v * 10 + (ch - '0');
    }
    return v;
}

pub fn run() void {
    var opt = render.Options{};
    var args = os.Args{};
    var arg_buf: [128]u8 = undefined;
    var count: usize = 0;
    while (args.next(&arg_buf)) |arg| {
        count += 1;
        if (count > flags.max_flags) {
            opt.bad_flag = true;
            break;
        }
        switch (flags.apply(&opt, arg)) {
            .render => {},
            .version => return os.writeStdout("ggccstatus " ++ version ++ "\n"),
            .help => return os.writeStdout(flags.help_text),
        }
    }

    // Run by hand in a terminal: explain instead of waiting for input that will never come.
    if (os.stdinIsConsole()) return os.writeStdout(flags.help_text);

    var in_buf: [stdin_cap]u8 = undefined;
    const data = in_buf[0..os.readStdin(&in_buf)];
    var input: scan.Input = undefined;
    scan.scan(data, &input);

    var env = render.Env{ .now = os.now(), .windows = os.is_windows };
    var small: [32]u8 = undefined;
    if (test_hooks) {
        if (os.getenv("GGCC_TEST_NOW", &small)) |v| env.now = parseInt(v) orelse env.now;
        if (os.getenv("GGCC_TEST_PANIC", &small)) |v| _ = tripSafetyCheck(v.len + data.len + 1);
    }
    if (os.getenv("COLUMNS", &small)) |v| {
        if (parseInt(v)) |n| {
            if (n > 0 and n < 100_000) env.columns = @intCast(n);
        }
    }
    env.no_color = os.envIsSet("NO_COLOR");

    // A home or profile directory too long for these buffers only costs the `~` prefix or the
    // profile name, so "too long" is treated like "unset" here.
    var home_buf: [git.max_path]u8 = undefined;
    env.home = os.getenv(if (os.is_windows) "USERPROFILE" else "HOME", &home_buf) orelse "";
    var config_buf: [git.max_path]u8 = undefined;
    env.config_dir = os.getenv("CLAUDE_CONFIG_DIR", &config_buf) orelse "";

    var branch_buf: [128]u8 = undefined;
    if (input.wt_branch.has()) {
        env.branch = input.wt_branch.slice();
    } else if (!opt.no_git and opt.segments & (@as(u16, 1) << @intFromEnum(render.Seg.branch)) != 0) {
        const from_cwd = input.cwd.has();
        const cwd = if (from_cwd) input.cwd.slice() else input.ws_dir.slice();
        // A path that was cut to fit the buffer names some other directory; do not look there.
        const cut = if (from_cwd) input.cwd.truncated else input.ws_dir.truncated;
        // GIT_DIR and the ceiling list change where it is allowed to look. If either is too long
        // to read, guessing would mean looking somewhere the user ruled out, so show no branch.
        var git_dir_buf: [git.max_path]u8 = undefined;
        var ceil_buf: [git.max_path]u8 = undefined;
        const git_dir = os.env("GIT_DIR", &git_dir_buf);
        const ceilings = os.env("GIT_CEILING_DIRECTORIES", &ceil_buf);
        if (cwd.len > 0 and !cut and git_dir != .too_long and ceilings != .too_long) {
            env.branch = git.findBranch(os.Fs.init(), .{
                .cwd = cwd,
                .git_dir = if (git_dir == .value) git_dir.value else "",
                .ceilings = if (ceilings == .value) ceilings.value else "",
                .windows = os.is_windows,
            }, &branch_buf);
        }
    }

    var out: [render.out_cap]u8 = undefined;
    os.writeStdout(render.render(&input, opt, env, &out));
}

// Windows: our own entry point, so std's startup code and its imports are not linked.
pub const wWinMainCRTStartup = {};
fn winEntry() callconv(.winapi) noreturn {
    run();
    os.exit(0);
}
comptime {
    if (os.is_windows) @export(&winEntry, .{ .name = "wWinMainCRTStartup" });
}

// Linux: std's _start calls this.
pub fn main(init: std.process.Init.Minimal) void {
    if (!os.is_windows) os.initPosix(init.args.vector, init.environ.block.view().slice);
    run();
    os.exit(0);
}
