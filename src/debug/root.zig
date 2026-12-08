//! zui's checks of itself, which a build turns on with an option of
//! `build/debug.zig`.
//!
//! - `stale`: after each frame, runs every view the frame skipped and
//!   reports one that would declare other than the window shows
//!   (`-Dstale-check`).

pub const stale = @import("stale.zig");

test {
    _ = stale;
}
