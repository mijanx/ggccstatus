//! Linux-only calibration program for the rusage launcher's --hwm mode (spike/rusage.zig):
//!
//!   pages <n>      writes one byte into each of the first n pages of a 16 MiB static buffer
//!
//! Each page written becomes resident, so the peak resident set of `pages 1000` must exceed that
//! of `pages 0` by 1000 pages, give or take one. CI checks this, so that the launcher's peak
//! memory figure is known to be exact rather than assumed to be.
const std = @import("std");
const linux = std.os.linux;

pub const std_options: std.Options = .{ .enable_segfault_handler = false, .signal_stack_size = null };

pub const panic = std.debug.FullPanic(panicFn);
fn panicFn(_: []const u8, _: ?usize) noreturn {
    linux.exit_group(125);
}

const page = 4096;
var buf: [4096 * page]u8 = undefined;

pub fn main(init: std.process.Init.Minimal) void {
    const args = init.args.vector;
    if (args.len != 2) linux.exit_group(2);
    const n = std.fmt.parseInt(usize, std.mem.span(args[1]), 10) catch linux.exit_group(2);
    if (n > buf.len / page) linux.exit_group(2);
    var i: usize = 0;
    while (i < n) : (i += 1) {
        @as(*volatile u8, &buf[i * page]).* = 1;
    }
}
