//! Root file of the test-hooks build (tools/build.sh). Identical to the release program except
//! that it honours two environment variables used by the end-to-end tests:
//!   GGCC_TEST_NOW=<unix seconds>   fixed clock, so output does not depend on when the test runs
//!   GGCC_TEST_PANIC=1              trip a safety check, to prove the panic path prints a line and exits 0
//! The release build contains neither.
const m = @import("main.zig");

pub const ggcc_test_hooks = true;

pub const panic = m.panic;
pub const std_options = m.std_options;
pub const wWinMainCRTStartup = {};
pub const main = m.main;

comptime {
    _ = m;
}
