//! The Zig program's scan and render as one C function, `line_zig`, for experiments/c-cpp-assembly/cross_check.c.
//! The structures are those of that folder's system.h.
const std = @import("std");
const scan = @import("src/scan.zig");
const render = @import("src/render.zig");

const Options = extern struct { lines: u8, colour: u8, bar: u8, padding: u8, ascii: u8, no_git: u8, is_bad: u8, unused: u8, segments: u32 };
const Slice = extern struct {
    at: [*]const u8,
    size: usize,
    fn get(self: Slice) []const u8 {
        return self.at[0..self.size];
    }
};
const Around = extern struct { now: i64, columns: u32, no_colour: u32, home: Slice, config: Slice, branch: Slice };

export fn line_zig(json: [*]const u8, size: usize, o: *const Options, a: *const Around, to: *[render.out_cap]u8) usize {
    var input: scan.Input = undefined;
    scan.scan(json[0..size], &input);
    return render.render(&input, .{
        .lines = o.lines,
        .color = @enumFromInt(o.colour),
        .segments = @intCast(o.segments),
        .bar = o.bar,
        .ascii = o.ascii != 0,
        .padding = o.padding,
        .bad_flag = o.is_bad != 0,
    }, .{
        .now = a.now,
        .columns = a.columns,
        .no_color = a.no_colour != 0,
        .home = a.home.get(),
        .config_dir = a.config.get(),
        .branch = if (input.wt_branch.has()) input.wt_branch.slice() else a.branch.get(),
        .windows = false,
    }, to).len;
}
