//! Phase 2 spike: the smallest program that exercises the real I/O path.
//! Reads stdin to end of input, extracts model.display_name naively, writes one line.
//! It exists to measure startup cost and the import table; it is not the product.
const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;

const win = struct {
    const HANDLE = ?*anyopaque;
    extern "kernel32" fn GetStdHandle(nStdHandle: u32) callconv(.winapi) HANDLE;
    extern "kernel32" fn ReadFile(h: HANDLE, buf: [*]u8, len: u32, read: *u32, overlapped: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn WriteFile(h: HANDLE, buf: [*]const u8, len: u32, written: *u32, overlapped: ?*anyopaque) callconv(.winapi) i32;
    extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;
    const STD_INPUT_HANDLE: u32 = @bitCast(@as(i32, -10));
    const STD_OUTPUT_HANDLE: u32 = @bitCast(@as(i32, -11));
};

fn readAll(buf: []u8) usize {
    var n: usize = 0;
    if (is_windows) {
        const h = win.GetStdHandle(win.STD_INPUT_HANDLE);
        while (n < buf.len) {
            var got: u32 = 0;
            if (win.ReadFile(h, buf.ptr + n, @intCast(buf.len - n), &got, null) == 0 or got == 0) break;
            n += got;
        }
    } else {
        const linux = std.os.linux;
        while (n < buf.len) {
            const rc: isize = @bitCast(linux.read(0, buf.ptr + n, buf.len - n));
            if (rc <= 0) break;
            n += @intCast(rc);
        }
    }
    return n;
}

fn writeAll(bytes: []const u8) void {
    var off: usize = 0;
    if (is_windows) {
        const h = win.GetStdHandle(win.STD_OUTPUT_HANDLE);
        while (off < bytes.len) {
            var put: u32 = 0;
            if (win.WriteFile(h, bytes.ptr + off, @intCast(bytes.len - off), &put, null) == 0 or put == 0) break;
            off += put;
        }
    } else {
        const linux = std.os.linux;
        while (off < bytes.len) {
            const rc: isize = @bitCast(linux.write(1, bytes.ptr + off, bytes.len - off));
            if (rc <= 0) break;
            off += @intCast(rc);
        }
    }
}

fn run() void {
    var in: [65536]u8 = undefined;
    const n = readAll(&in);
    const data = in[0..n];

    var out: [256]u8 = undefined;
    var len: usize = 0;
    const prefix = "ggccstatus spike: ";
    @memcpy(out[0..prefix.len], prefix);
    len = prefix.len;

    const key = "\"display_name\":\"";
    if (std.mem.indexOf(u8, data, key)) |i| {
        const start = i + key.len;
        var end = start;
        while (end < data.len and data[end] != '"' and end - start < 64) end += 1;
        @memcpy(out[len..][0 .. end - start], data[start..end]);
        len += end - start;
    } else {
        out[len] = '?';
        len += 1;
    }
    out[len] = '\n';
    len += 1;
    writeAll(out[0..len]);
}

// Linux uses std's startup code. Its crash handlers print a trace to stderr and pull in 190 KB
// of debug code, so they are switched off. A hardware fault would still end the process with a
// signal; safety-checked code reports its failures through the panic handler below instead.
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .signal_stack_size = null };

// Any safety-check failure still has to produce a line and exit 0 (PLAN.md rule 6).
pub const panic = std.debug.FullPanic(panicFn);
fn panicFn(_: []const u8, _: ?usize) noreturn {
    writeAll("ggccstatus !panic\n");
    if (is_windows) win.ExitProcess(0);
    std.os.linux.exit_group(0);
}

// Windows: our own entry point, so std's startup (and its imports) is not linked.
pub const wWinMainCRTStartup = {};
fn winEntry() callconv(.winapi) noreturn {
    run();
    win.ExitProcess(0);
}
comptime {
    if (is_windows) @export(&winEntry, .{ .name = "wWinMainCRTStartup" });
}

// Linux: std's _start calls this.
pub fn main() void {
    run();
}
