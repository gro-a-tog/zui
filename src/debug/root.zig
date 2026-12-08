//! zui's checks of itself, which a build turns on with an option of
//! `build/debug.zig`.
//!
//! - `stale`: after each frame, runs every view the frame skipped and
//!   reports one that would declare other than the window shows
//!   (`-Dstale-check`).
//! - `hang`: watches the main loop from a task of its own and reports a
//!   frame that takes too long, with the stage it is in (on in debug
//!   builds, `-Dhang-monitor` in others).

pub const hang = @import("hang.zig");
pub const stale = @import("stale.zig");

test {
    _ = hang;
    _ = stale;
}
