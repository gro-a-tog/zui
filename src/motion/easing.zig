//! An easing maps how much of a transition's time has passed to how much of
//! its change has happened.
//!
//! Modelled on `std.Io.Timeout`: a tagged union of the few kinds there are,
//! with the common values declared on it and the methods switching on the
//! kind.

const std = @import("std");
const Bezier = @import("Bezier.zig");
const Linear = @import("Linear.zig");
const Spring = @import("Spring.zig");
const Steps = @import("Steps.zig");

/// The timing functions of CSS. Each is 0 at 0 and 1 at 1, and holds those
/// values outside, but a `linear()` function, which goes where its points
/// say. A spring between swings past 1 and back, as an overshooting
/// `cubic-bezier()` does.
pub const Easing = union(enum) {
    /// The change keeps pace with the time.
    linear,
    bezier: Bezier,
    steps: Steps,
    /// CSS's `linear()` with control points, of css-easing-2 §2.1.
    linear_points: Linear,
    /// `spring()`, as WebKit reads it: a spring released toward the end,
    /// at real time.
    spring: Spring.Curve,

    pub const Points = Linear;

    pub const ease: Easing = .{ .bezier = .ease };
    pub const ease_in: Easing = .{ .bezier = .ease_in };
    pub const ease_out: Easing = .{ .bezier = .ease_out };
    pub const ease_in_out: Easing = .{ .bezier = .ease_in_out };
    pub const step_start: Easing = .{ .steps = .start };
    pub const step_end: Easing = .{ .steps = .end };

    /// The change that has happened when `progress` of the time has passed.
    pub fn at(easing: Easing, progress: f32) f32 {
        return switch (easing) {
            .linear => std.math.clamp(progress, 0, 1),
            .bezier => |curve| curve.at(progress),
            .steps => |steps| steps.at(progress),
            .linear_points => |points| points.at(progress),
            .spring => |curve| curve.at(progress),
        };
    }

    /// How fast the change happens at `progress`, from 0 to 1: the
    /// derivative of `at`. Steps do not move between their jumps, so theirs
    /// is 0.
    pub fn slope(easing: Easing, progress: f32) f32 {
        return switch (easing) {
            .linear => 1,
            .bezier => |curve| curve.slope(progress),
            .steps => 0,
            .linear_points => |points| points.slope(progress),
            .spring => |curve| curve.slope(progress),
        };
    }
};

test "every easing starts at 0 and ends at 1" {
    const easings = [_]Easing{
        .linear,
        .ease,
        .ease_in,
        .ease_out,
        .ease_in_out,
        .step_start,
        .step_end,
        .{ .steps = .{ .count = 5, .jump = .none } },
        .{ .steps = .{ .count = 5, .jump = .both } },
        .{ .bezier = .{ .x1 = 0.3, .y1 = -0.6, .x2 = 0.7, .y2 = 1.6 } },
        .{ .spring = .{ .spring = .{ .stiffness = 199.25, .damping = 11 }, .velocity = 5.5 } },
    };
    for (easings) |easing| {
        try std.testing.expectEqual(@as(f32, 0), easing.at(0));
        try std.testing.expectEqual(@as(f32, 1), easing.at(1));
        try std.testing.expectEqual(@as(f32, 0), easing.at(-1));
        try std.testing.expectEqual(@as(f32, 1), easing.at(2));
    }
}

test "a linear() function goes where its points say" {
    // css-easing-2 §2.1.3: linear(0, 0.25 75%, 1).
    const slow: Easing = .{ .linear_points = .{ .points = &.{ .{ .input = 0, .output = 0 }, .{ .input = 0.75, .output = 0.25 }, .{ .input = 1, .output = 1 } } } };
    try std.testing.expectApproxEqAbs(@as(f32, 0.125), slow.at(0.375), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0.625), slow.at(0.875), 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 3), slow.slope(0.9), 1e-6);
}

test "linear keeps pace" {
    const linear: Easing = .linear;
    try std.testing.expectEqual(@as(f32, 0.25), linear.at(0.25));
    try std.testing.expectEqual(@as(f32, 1), linear.slope(0.25));
}
