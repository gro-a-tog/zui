//! zui's checks of itself. `stale` reports a view that would declare other
//! than the window shows (`-Dstale-check`), `hang` reports a frame that
//! takes too long, with the stage it is in (on in debug builds,
//! `-Dhang-monitor` in others), and `lifetimes` stops a debug build at a
//! box that points to the stack of its body.

pub const hang = @import("hang.zig");
pub const lifetimes = @import("lifetimes.zig");
pub const stale = @import("stale.zig");

test {
    _ = hang;
    _ = lifetimes;
    _ = stale;
}
