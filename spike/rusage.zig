//! Linux-only benchmark helper: runs a command and reports that command's own resource usage.
//!
//!   rusage <program> [args...]      stdin and stdout pass straight through to the program;
//!                                   one line "ggcc-rusage maxrss_kb=N cpu_us=N exit=N" goes to stderr.
//!
//! Why it exists: on Linux a process's peak-memory counter (ru_maxrss) survives exec and starts
//! from the footprint of whatever forked it. Measured from a Python harness, every small program
//! therefore appears to peak at Python's own size. A child forked from this helper starts from
//! the helper's few pages instead, so what the kernel has to account is essentially the program's
//! own memory.
//!
//! The figure is approximate. It includes the few pages the helper itself had resident at the
//! fork. And the kernel adds a process's resident-page counts to the total it reports only in
//! batches, so a program that touches just a handful of pages before exiting can be reported as
//! 0. Read it as "about this much, or too small to have been accounted", never as an exact size.
//! For programs measured in megabytes it is accurate enough to compare.
const std = @import("std");
const linux = std.os.linux;

pub const std_options: std.Options = .{ .enable_segfault_handler = false, .signal_stack_size = null };

pub const panic = std.debug.FullPanic(panicFn);
fn panicFn(_: []const u8, _: ?usize) noreturn {
    linux.exit_group(125);
}

fn rc(v: usize) isize {
    return @bitCast(v);
}

fn put(buf: []u8, n: *usize, text: []const u8) void {
    @memcpy(buf[n.*..][0..text.len], text);
    n.* += text.len;
}

fn putInt(buf: []u8, n: *usize, v: u64) void {
    var tmp: [20]u8 = undefined;
    var i: usize = tmp.len;
    var x = v;
    while (true) {
        i -= 1;
        tmp[i] = @intCast('0' + x % 10);
        x /= 10;
        if (x == 0) break;
    }
    put(buf, n, tmp[i..]);
}

pub fn main(init: std.process.Init.Minimal) void {
    const args = init.args.vector;
    if (args.len < 2) linux.exit_group(126);
    // The kernel's argv array is null-terminated, so the tail after our own name is a valid argv.
    const child_argv: [*:null]const ?[*:0]const u8 = @ptrCast(args.ptr + 1);
    const envp: [*:null]const ?[*:0]const u8 = init.environ.block.slice.ptr;

    const pid = rc(linux.fork());
    if (pid < 0) linux.exit_group(126);
    if (pid == 0) {
        _ = linux.execve(args[1], child_argv, envp);
        linux.exit_group(127);
    }

    var raw_status: i32 = 0;
    var ru: linux.rusage = undefined;
    while (true) {
        const r = rc(linux.wait4(@intCast(pid), &raw_status, 0, &ru));
        if (r == -4) continue; // EINTR
        if (r < 0) linux.exit_group(126);
        break;
    }
    const status: u32 = @bitCast(raw_status);
    const exited = status & 0x7f == 0;
    const code: u64 = if (exited) (status >> 8) & 0xff else 128 + (status & 0x7f);
    const cpu_us: u64 = @intCast((ru.utime.sec + ru.stime.sec) * 1_000_000 + ru.utime.usec + ru.stime.usec);

    var line: [128]u8 = undefined;
    var n: usize = 0;
    put(&line, &n, "ggcc-rusage maxrss_kb=");
    putInt(&line, &n, @intCast(ru.maxrss));
    put(&line, &n, " cpu_us=");
    putInt(&line, &n, cpu_us);
    put(&line, &n, " exit=");
    putInt(&line, &n, code);
    put(&line, &n, "\n");
    _ = linux.write(2, &line, n);
    linux.exit_group(@intCast(code & 0xff));
}
