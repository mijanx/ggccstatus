//! Development tool: prints the actual output of every golden case as a stream that
//! tools/golden.py splits into tests/golden/<name>.txt. Each record is
//! "### <name> <byte length>\n" followed by the bytes. The stream goes to stderr because
//! std.debug.print is the one output call that needs no I/O setup; this tool is never shipped.
//! Lives at the repository root so it can reach tests/ and fixtures/.
const std = @import("std");
const render = @import("src/render.zig");
const cases = @import("tests/cases.zig");

pub fn main() void {
    for (cases.cases) |case| {
        var storage: [render.out_cap]u8 = undefined;
        const out = cases.run(case, &storage);
        std.debug.print("### {s} {d}\n{s}", .{ case.name, out.len, out });
    }
    // The one display state that is a constant, not a rendering (PLAN.md 6.4, "Internal panic").
    std.debug.print("### state-internal-panic {d}\n{s}", .{ render.fallback_panic.len, render.fallback_panic });
}
