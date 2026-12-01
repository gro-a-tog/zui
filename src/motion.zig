//! The math behind transitions: easing curves, springs, and interpolation,
//! with no user interface in it.
//!
//! Nothing here allocates and nothing reads a clock. Time comes in as
//! `std.Io.Timestamp` and `std.Io.Duration` values.

const std = @import("std");

pub const Bezier = @import("motion/Bezier.zig");
pub const Easing = @import("motion/easing.zig").Easing;
pub const Steps = @import("motion/Steps.zig");

test {
    std.testing.refAllDecls(@This());
}
