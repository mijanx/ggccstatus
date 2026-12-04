//! Benchmark baseline: a native executable that does nothing. Its cost is the process-creation floor.
const std = @import("std");
const builtin = @import("builtin");

const is_windows = builtin.os.tag == .windows;

extern "kernel32" fn ExitProcess(code: u32) callconv(.winapi) noreturn;

// Linux uses std's startup code. Its crash handlers print a trace to stderr and pull in 190 KB
// of debug code, so they are switched off. A hardware fault would still end the process with a
// signal; safety-checked code reports its failures through the panic handler below instead.
pub const std_options: std.Options = .{ .enable_segfault_handler = false, .signal_stack_size = null };

pub const panic = std.debug.FullPanic(panicFn);
fn panicFn(_: []const u8, _: ?usize) noreturn {
    if (is_windows) ExitProcess(0);
    std.os.linux.exit_group(0);
}

pub const wWinMainCRTStartup = {};
fn winEntry() callconv(.winapi) noreturn {
    ExitProcess(0);
}
comptime {
    if (is_windows) @export(&winEntry, .{ .name = "wWinMainCRTStartup" });
}

pub fn main() void {}
