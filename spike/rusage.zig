//! Linux-only benchmark helper: runs a command and reports that command's own resource usage.
//!
//!   rusage [--hwm] <program> [args...]   stdin and stdout pass straight through to the program;
//!       one line "ggcc-rusage maxrss_kb=N [hwm_kb=N] cpu_us=N exit=N" goes to stderr.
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
//!
//!   rusage --hwm <program> [args...]   also reports hwm_kb=N: the program's peak resident set.
//!
//! With --hwm the program is started under ptrace and stopped at its exit, after its last
//! instruction but before its memory is released, and VmHWM is read from /proc/<pid>/status. On
//! current kernels (7.0 was checked) /proc adds up the kernel's per-CPU resident-page counters
//! exactly instead of reading the batched total that ru_maxrss reports, and at the exit stop
//! nothing has been unmapped yet, so the figure is the program's peak to the page. Whether a given
//! kernel does this is not assumed: spike/pages.zig calibrates it (1000 pages touched must add
//! 4000 KB), and CI and tools/bench-linux.sh run that calibration before trusting the figure. A
//! single program's peak still varies by a page or two from run to run, because the stack starts
//! at a random offset. The stop adds kernel work, so use the line without --hwm for CPU time.
//! Later execs by the program (a shell or `env` wrapper) are let through. hwm_kb is -1 if /proc
//! could not be read.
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

/// VmHWM in kB from /proc/<pid>/status, or -1.
fn readHwm(pid: linux.pid_t) i64 {
    var path: [64]u8 = undefined;
    var n: usize = 0;
    put(&path, &n, "/proc/");
    putInt(&path, &n, @intCast(pid));
    put(&path, &n, "/status");
    path[n] = 0;
    const fd_rc = rc(linux.openat(linux.AT.FDCWD, @ptrCast(&path), .{ .ACCMODE = .RDONLY, .CLOEXEC = true }, 0));
    if (fd_rc < 0) return -1;
    const fd: linux.fd_t = @intCast(fd_rc);
    defer _ = linux.close(fd);
    var buf: [8192]u8 = undefined;
    var len: usize = 0;
    while (len < buf.len) {
        const r = rc(linux.read(fd, buf[len..].ptr, buf.len - len));
        if (r == -4) continue;
        if (r <= 0) break;
        len += @intCast(r);
    }
    const key = "\nVmHWM:";
    const at = std.mem.indexOf(u8, buf[0..len], key) orelse return -1;
    var i = at + key.len;
    while (i < len and (buf[i] == ' ' or buf[i] == '\t')) i += 1;
    var v: i64 = 0;
    var digits: usize = 0;
    while (i < len and buf[i] >= '0' and buf[i] <= '9') : (i += 1) {
        v = v * 10 + (buf[i] - '0');
        digits += 1;
    }
    return if (digits == 0) -1 else v;
}

pub fn main(init: std.process.Init.Minimal) void {
    const args = init.args.vector;
    const hwm_mode = args.len >= 2 and std.mem.eql(u8, std.mem.span(args[1]), "--hwm");
    const first: usize = if (hwm_mode) 2 else 1;
    if (args.len < first + 1) linux.exit_group(126);
    // The kernel's argv array is null-terminated, so the tail after our own arguments is a valid argv.
    const child_argv: [*:null]const ?[*:0]const u8 = @ptrCast(args.ptr + first);
    const envp: [*:null]const ?[*:0]const u8 = init.environ.block.slice.ptr;

    const pid = rc(linux.fork());
    if (pid < 0) linux.exit_group(126);
    if (pid == 0) {
        // Under --hwm the program stops with SIGTRAP when execve succeeds; nothing else changes.
        if (hwm_mode and rc(linux.ptrace(linux.PTRACE.TRACEME, 0, 0, 0, 0)) != 0) {
            const msg = "ggcc-rusage: ptrace is not permitted here (kernel.yama.ptrace_scope 2 or 3?), so --hwm cannot work\n";
            _ = linux.write(2, msg, msg.len);
            linux.exit_group(126);
        }
        _ = linux.execve(args[first], child_argv, envp);
        linux.exit_group(127);
    }

    var raw_status: i32 = 0;
    var ru: linux.rusage = undefined;
    var hwm: i64 = -1;
    var seen_exec = false;
    while (true) {
        const r = rc(linux.wait4(@intCast(pid), &raw_status, 0, &ru));
        if (r == -4) continue; // EINTR
        if (r < 0) linux.exit_group(126);
        const st: u32 = @bitCast(raw_status);
        if (st & 0xff != 0x7f) break; // exited or killed: done
        // A ptrace stop (only possible under --hwm).
        const sig = (st >> 8) & 0xff;
        const event = st >> 16;
        var deliver: usize = 0;
        if (sig == @intFromEnum(linux.SIG.TRAP) and event == linux.PTRACE.EVENT.EXIT) {
            hwm = readHwm(@intCast(pid));
        } else if (sig == @intFromEnum(linux.SIG.TRAP) and event == linux.PTRACE.EVENT.EXEC) {
            // A later execve by the program itself: nothing to deliver.
        } else if (sig == @intFromEnum(linux.SIG.TRAP) and event == 0 and !seen_exec) {
            seen_exec = true;
            // TRACEEXEC turns later execs into event stops; without it each one would raise a
            // SIGTRAP that would be passed on and kill the program.
            const opts = linux.PTRACE.O.TRACEEXIT | linux.PTRACE.O.TRACEEXEC | linux.PTRACE.O.EXITKILL;
            _ = linux.ptrace(linux.PTRACE.SETOPTIONS, @intCast(pid), 0, opts, 0);
        } else {
            deliver = sig; // an ordinary signal for the program: pass it on unchanged
        }
        if (rc(linux.ptrace(linux.PTRACE.CONT, @intCast(pid), 0, deliver, 0)) != 0) linux.exit_group(126);
    }
    const status: u32 = @bitCast(raw_status);
    const exited = status & 0x7f == 0;
    const code: u64 = if (exited) (status >> 8) & 0xff else 128 + (status & 0x7f);
    const cpu_us: u64 = @intCast((ru.utime.sec + ru.stime.sec) * 1_000_000 + ru.utime.usec + ru.stime.usec);

    var line: [160]u8 = undefined;
    var n: usize = 0;
    put(&line, &n, "ggcc-rusage maxrss_kb=");
    putInt(&line, &n, @intCast(ru.maxrss));
    if (hwm_mode) {
        put(&line, &n, " hwm_kb=");
        if (hwm < 0) put(&line, &n, "-1") else putInt(&line, &n, @intCast(hwm));
    }
    put(&line, &n, " cpu_us=");
    putInt(&line, &n, cpu_us);
    put(&line, &n, " exit=");
    putInt(&line, &n, code);
    put(&line, &n, "\n");
    _ = linux.write(2, &line, n);
    linux.exit_group(@intCast(code & 0xff));
}
