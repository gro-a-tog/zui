//! zui's checks of itself, each turned on by a build option.
//!
//! - `stale`: after each frame, runs every view the frame skipped and
//!   reports one that would declare other than the window shows
//!   (`-Dstale-check`).
//! - `hang`: reports a frame that takes too long, with the stage it is in
//!   (on in debug builds, `-Dhang-monitor` in others).

pub const hang = @import("hang.zig");
pub const stale = @import("stale.zig");

test {
    _ = hang;
    _ = stale;
}
