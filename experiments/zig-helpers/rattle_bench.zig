//! Development aid for experiments/rattle-renderer: the pure work of one status line (scan and render), done
//! many times over in one process. Usage: rattle_bench COUNT < payload.json   It prints the last line.
const std = @import("std");
const os = @import("src/os.zig");
const scan = @import("src/scan.zig");
const render = @import("src/render.zig");

pub fn main(init: std.process.Init.Minimal) void {
    os.initPosix(init.args.vector, init.environ.block.view().slice);
    var args = os.Args{};
    var arg_buf: [32]u8 = undefined;
    const count = std.fmt.parseInt(usize, args.next(&arg_buf) orelse "1", 10) catch 1;
    var in_buf: [64 * 1024]u8 = undefined;
    const data = in_buf[0..os.readStdin(&in_buf)];
    var out: [render.out_cap]u8 = undefined;
    var line: []const u8 = "";
    for (0..count) |_| {
        std.mem.doNotOptimizeAway(data.ptr);
        var input: scan.Input = undefined;
        scan.scan(data, &input);
        line = render.render(&input, .{}, .{ .now = 1796341000, .columns = 200, .home = "/home/user", .branch = "main", .windows = false }, &out);
        std.mem.doNotOptimizeAway(line.ptr);
    }
    os.writeStdout(line);
}
