//! The math behind transitions: easing curves, springs, and interpolation,
//! with no user interface in it.
//!
//! Nothing here allocates and nothing reads a clock. Time comes in as
//! `std.Io.Timestamp` and `std.Io.Duration` values.

const std = @import("std");

pub const Bezier = @import("motion/Bezier.zig");
pub const css = @import("motion/css.zig");
pub const Easing = @import("motion/easing.zig").Easing;
pub const Spring = @import("motion/Spring.zig");
pub const Steps = @import("motion/Steps.zig");
pub const Timing = @import("motion/transition.zig").Timing;
pub const Transition = @import("motion/transition.zig").Transition;

pub const functions = @import("motion/functions.zig");
pub const interpolate = @import("motion/interpolate.zig");
pub const lerp = interpolate.lerp;
pub const matrix = @import("motion/matrix.zig");
pub const time = @import("motion/time.zig");

test {
    std.testing.refAllDecls(@This());
}
