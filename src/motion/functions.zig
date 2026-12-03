//! A transform on its way from one list of transform functions to another
//! whose functions pair up with it, as css-transforms-1
//! §interpolation-of-transforms interpolates two such lists: function by
//! function, each by its numbers (§interpolation-of-transform-functions),
//! so that an angle keeps its turns. A turn from 0 to 360 degrees turns
//! once, where `matrix.Transition` would not move, since the two matrices
//! are the same.
//!
//! The functions are those of a list in the order a translation, a turn
//! about x, about y and about z, and a scale, which is the order `style.
//! Transforms` holds them in. A list that leaves one out holds it at its
//! identity value, which is how the section pads the shorter of two lists.
//!
//! `Between` is the way from one list's functions to another's with no
//! time in it, which a transition of CSS moves along by the output of its
//! timing function, as `motion.css.Run` times it, so that it reverses as
//! css-transitions-1 §3 says. `Transition` moves the functions in time, and
//! carries the speed of each over when it retargets, as `motion.Transition`
//! does for a value a program moves itself.
//!
//! Modelled on `matrix.zig`, after std/math/complex.zig: value types whose
//! methods take and return values.

const std = @import("std");
const Timestamp = std.Io.Timestamp;
const space = @import("../space.zig");
const interpolate = @import("interpolate.zig");
const transition = @import("transition.zig");
const Mat4 = space.Mat4;
const Vec3 = space.Vec3;
const Timing = transition.Timing;

/// The numbers of a list of transform functions.
pub const Parts = struct {
    /// In logical pixels.
    translate: Vec3 = .zero,
    /// In degrees about x, then y, then z.
    rotate: Vec3 = .zero,
    scale: Vec3 = .{ .x = 1, .y = 1, .z = 1 },

    pub const identity: Parts = .{};

    /// The matrix of the functions, the first applied last, as a list of
    /// transform functions multiplies from the left (css-transforms-1
    /// §transform-rendering).
    pub fn matrix(parts: Parts) Mat4 {
        const radians = std.math.pi / 180.0;
        return Mat4.translation(parts.translate)
            .times(.rotationX(parts.rotate.x * radians))
            .times(.rotationY(parts.rotate.y * radians))
            .times(.rotationZ(parts.rotate.z * radians))
            .times(.scaling(parts.scale));
    }
};

/// The way from the functions of one list to those of another that pairs
/// up with it, with no time in it: each function by its numbers.
pub const Between = struct {
    from: Parts,
    to: Parts,

    /// The functions `fraction` of the way from `from` to `to`, which may
    /// lie outside them, as a timing function that swings past its end
    /// takes it.
    pub fn partsAt(between: Between, fraction: f32) Parts {
        return interpolate.lerp(Parts, between.from, between.to, fraction);
    }

    /// The matrix of the functions `fraction` of the way.
    pub fn at(between: Between, fraction: f32) Mat4 {
        return between.partsAt(fraction).matrix();
    }
};

/// A transition of the functions of a list, which waits out a delay and
/// retargets as any transition does. Once it is done it gives the matrix of
/// the list it went to.
pub const Transition = struct {
    parts: transition.Transition(Parts),

    /// A transition from `from` to `to` that starts at rest at `start`.
    /// Before `start` it stays at `from`, so a later `start` is a delay.
    pub fn init(from: Parts, to: Parts, start: Timestamp, timing: Timing) Transition {
        return .{ .parts = .init(from, to, start, timing) };
    }

    /// The functions at `now`.
    pub fn partsAt(self: Transition, now: Timestamp) Parts {
        return self.parts.at(now);
    }

    /// The matrix at `now`.
    pub fn at(self: Transition, now: Timestamp) Mat4 {
        return self.parts.at(now).matrix();
    }

    /// Whether the functions have arrived by `now`.
    pub fn isDone(self: Transition, now: Timestamp) bool {
        return self.parts.isDone(now);
    }

    /// The time at which the functions arrive.
    pub fn end(self: Transition) Timestamp {
        return self.parts.end();
    }

    /// A transition to `to` that takes over at `now`, from the functions
    /// this one shows then and at the speed each of them moves then, as
    /// `motion.Transition.retarget` hands one over.
    pub fn retarget(self: Transition, to: Parts, now: Timestamp, timing: Timing) Transition {
        return .{ .parts = .moving(self.parts.at(now), self.parts.velocityAt(now), to, now, timing) };
    }
};

const testing = std.testing;
const pi = std.math.pi;

fn expectMatrix(expected: Mat4, actual: Mat4) !void {
    const rows = [_][2]space.Vec4{ .{ expected.r0, actual.r0 }, .{ expected.r1, actual.r1 }, .{ expected.r2, actual.r2 }, .{ expected.r3, actual.r3 } };
    for (rows) |pair| {
        try testing.expectApproxEqAbs(pair[0].x, pair[1].x, 1e-4);
        try testing.expectApproxEqAbs(pair[0].y, pair[1].y, 1e-4);
        try testing.expectApproxEqAbs(pair[0].z, pair[1].z, 1e-4);
        try testing.expectApproxEqAbs(pair[0].w, pair[1].w, 1e-4);
    }
}

fn ms(milliseconds: i64) Timestamp {
    return .{ .nanoseconds = @as(i96, milliseconds) * std.time.ns_per_ms };
}

const linear_second: Timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } };

test "a full turn turns once, through half a turn half way" {
    const turning: Transition = .init(.identity, .{ .rotate = .{ .x = 0, .y = 0, .z = 360 } }, ms(0), linear_second);
    try expectMatrix(.rotationZ(pi / 2.0), turning.at(ms(250)));
    try expectMatrix(.rotationZ(pi), turning.at(ms(500)));
    try expectMatrix(.rotationZ(3.0 * pi / 2.0), turning.at(ms(750)));
    try testing.expect(turning.isDone(ms(1000)));
}

test "each function moves by its numbers, the translation applied last" {
    const from: Parts = .{ .translate = .{ .x = 0, .y = 0, .z = 0 }, .scale = .{ .x = 1, .y = 1, .z = 1 } };
    const to: Parts = .{ .translate = .{ .x = 100, .y = 0, .z = 0 }, .rotate = .{ .x = 0, .y = 0, .z = 90 }, .scale = .{ .x = 3, .y = 3, .z = 1 } };
    const moving: Transition = .init(from, to, ms(0), linear_second);
    const half = Mat4.translation(.{ .x = 50, .y = 0, .z = 0 }).times(.rotationZ(pi / 4.0)).times(.scaling(.{ .x = 2, .y = 2, .z = 1 }));
    try expectMatrix(half, moving.at(ms(500)));
}

test "the way between two lists turns each function by its numbers, past its ends too" {
    const way: Between = .{ .from = .identity, .to = .{ .translate = .{ .x = 100, .y = 0, .z = 0 }, .rotate = .{ .x = 0, .y = 0, .z = 360 } } };
    try expectMatrix(Mat4.translation(.{ .x = 50, .y = 0, .z = 0 }).times(.rotationZ(pi)), way.at(0.5));
    try testing.expectApproxEqAbs(@as(f32, 396), way.partsAt(1.1).rotate.z, 1e-3);
    try testing.expectApproxEqAbs(@as(f32, -36), way.partsAt(-0.1).rotate.z, 1e-3);
}

test "a retarget goes on from the functions shown, at their speed" {
    const turning: Transition = .init(.identity, .{ .rotate = .{ .x = 0, .y = 0, .z = 360 } }, ms(0), linear_second);
    const back = turning.retarget(.identity, ms(500), linear_second);
    try expectMatrix(.rotationZ(pi), back.at(ms(500)));
    // It keeps turning forwards for a while before it heads back.
    try testing.expect(back.partsAt(ms(550)).rotate.z > 180);
    try expectMatrix(.identity, back.at(ms(1500)));
}
