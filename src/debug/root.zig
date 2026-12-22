//! zui's checks of itself, each turned on by a build option: `stale`
//! reports a view that would declare other than the window shows
//! (`-Dstale-check`), and `hang` reports a frame that takes too long, with
//! the stage it is in (on in debug builds, `-Dhang-monitor` in others).

pub const hang = @import("hang.zig");
pub const stale = @import("stale.zig");

test {
    _ = hang;
    _ = stale;
}
