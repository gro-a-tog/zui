//! A cubic Bezier easing, as CSS defines `cubic-bezier()`: a curve from
//! (0, 0) to (1, 1) bent by two control points, where x is how much of the
//! time has passed and y is how much of the change has happened.
//!
//! The curve gives x and y for a parameter, and an easing needs y for an x,
//! so `at` first solves for the parameter.
//!
//! Modelled on `std.Io.Duration`: a plain value with its named constants
//! declared on the type, so that `.ease_out` reads as a value of it.

const std = @import("std");
const assert = std.debug.assert;
const Bezier = @This();

/// The x of the first control point, from 0 to 1.
x1: f32,
/// The y of the first control point. Outside 0 to 1 the curve overshoots.
y1: f32,
/// The x of the second control point, from 0 to 1.
x2: f32,
/// The y of the second control point. Outside 0 to 1 the curve overshoots.
y2: f32,

pub const linear: Bezier = .{ .x1 = 0, .y1 = 0, .x2 = 1, .y2 = 1 };
pub const ease: Bezier = .{ .x1 = 0.25, .y1 = 0.1, .x2 = 0.25, .y2 = 1 };
pub const ease_in: Bezier = .{ .x1 = 0.42, .y1 = 0, .x2 = 1, .y2 = 1 };
pub const ease_out: Bezier = .{ .x1 = 0, .y1 = 0, .x2 = 0.58, .y2 = 1 };
pub const ease_in_out: Bezier = .{ .x1 = 0.42, .y1 = 0, .x2 = 0.58, .y2 = 1 };

/// How far the x that `solve` finds may lie from the x it was asked for.
pub const tolerance: f32 = 1e-6;

/// `solve` evaluates the curve at most this many times.
pub const max_iterations = newton_iterations + bisection_iterations;

const newton_iterations = 8;
/// Each one halves the bracket, and after 24 an `f32` has no room left.
const bisection_iterations = 24;

/// The change that has happened when `progress` of the time has passed. It
/// is 0 at and before 0, and 1 at and after 1.
pub fn at(curve: Bezier, progress: f32) f32 {
    if (progress <= 0) return 0;
    if (progress >= 1) return 1;
    return curve.y().at(curve.solve(progress));
}

/// How fast the change happens at `progress`: the derivative of `at` inside
/// the curve. At 0 and 1 it is the slope the curve leaves and arrives with.
/// Where the curve stands upright the slope reads as 0, which is what
/// browsers extend such a curve with.
pub fn slope(curve: Bezier, progress: f32) f32 {
    if (progress <= 0) return startSlope(curve.x1, curve.y1, curve.x2, curve.y2);
    if (progress >= 1) return startSlope(1 - curve.x2, 1 - curve.y2, 1 - curve.x1, 1 - curve.y1);
    const parameter = curve.solve(progress);
    const dx = curve.x().derivativeAt(parameter);
    if (dx < min_derivative) return 0;
    return curve.y().derivativeAt(parameter) / dx;
}

/// The parameter, from 0 to 1, at which the curve's x is within `tolerance`
/// of `progress`. Asserts that both control points have an x from 0 to 1,
/// which is what makes the answer the only one.
pub fn solve(curve: Bezier, progress: f32) f32 {
    assert(curve.x1 >= 0);
    assert(curve.x1 <= 1);
    assert(curve.x2 >= 0);
    assert(curve.x2 <= 1);
    const polynomial = curve.x();

    // Newton's method gets there in two or three steps on an ordinary curve.
    var parameter = progress;
    for (0..newton_iterations) |_| {
        const residual = polynomial.at(parameter) - progress;
        if (@abs(residual) <= tolerance) return parameter;
        const derivative = polynomial.derivativeAt(parameter);
        if (derivative < min_derivative) break;
        parameter = std.math.clamp(parameter - residual / derivative, 0, 1);
    }

    // Where the curve is nearly flat in x, Newton's method can circle the
    // answer. Halving a bracket cannot, because x only rises.
    var low: f32 = 0;
    var high: f32 = 1;
    parameter = progress;
    for (0..bisection_iterations) |_| {
        const residual = polynomial.at(parameter) - progress;
        if (@abs(residual) <= tolerance) break;
        if (residual < 0) low = parameter else high = parameter;
        parameter = (low + high) / 2;
    }
    return parameter;
}

/// Below this, x barely moves with the parameter and dividing by its
/// derivative gives nothing useful.
const min_derivative = 1e-6;

/// One coordinate of the curve as a polynomial of the parameter. Its ends
/// are fixed at 0 and 1, so two control values define it.
const Polynomial = struct {
    a: f32,
    b: f32,
    c: f32,

    fn init(first: f32, second: f32) Polynomial {
        const c = 3 * first;
        const b = 3 * (second - first) - c;
        return .{ .a = 1 - c - b, .b = b, .c = c };
    }

    fn at(polynomial: Polynomial, parameter: f32) f32 {
        return ((polynomial.a * parameter + polynomial.b) * parameter + polynomial.c) * parameter;
    }

    fn derivativeAt(polynomial: Polynomial, parameter: f32) f32 {
        return (3 * polynomial.a * parameter + 2 * polynomial.b) * parameter + polynomial.c;
    }
};

fn x(curve: Bezier) Polynomial {
    return .init(curve.x1, curve.x2);
}

fn y(curve: Bezier) Polynomial {
    return .init(curve.y1, curve.y2);
}

/// The slope a curve with these control points leaves (0, 0) with. When the
/// first control point sits on the start, the second one sets the direction.
fn startSlope(x1: f32, y1: f32, x2: f32, y2: f32) f32 {
    if (x1 > 0) return y1 / x1;
    if (y1 != 0) return 0;
    if (x2 > 0) return y2 / x2;
    if (y2 != 0) return 0;
    return 1;
}

const presets = [_]Bezier{ linear, ease, ease_in, ease_out, ease_in_out };

test at {
    // The references come from the definition of the curve, with the
    // parameter found by 200 halvings in double precision.
    const cases = [_]struct { curve: Bezier, values: [9]f32 }{
        .{ .curve = ease, .values = .{ 0.094796, 0.295244, 0.513315, 0.682541, 0.802403, 0.885229, 0.940765, 0.975625, 0.994316 } },
        .{ .curve = ease_in, .values = .{ 0.017027, 0.062282, 0.129577, 0.214861, 0.315357, 0.429120, 0.554814, 0.691634, 0.839428 } },
        .{ .curve = ease_out, .values = .{ 0.160572, 0.308366, 0.445186, 0.570880, 0.684643, 0.785139, 0.870423, 0.937718, 0.982973 } },
        .{ .curve = ease_in_out, .values = .{ 0.019722, 0.081660, 0.187396, 0.331884, 0.500000, 0.668116, 0.812604, 0.918340, 0.980278 } },
        .{ .curve = linear, .values = .{ 0.1, 0.2, 0.3, 0.4, 0.5, 0.6, 0.7, 0.8, 0.9 } },
    };
    for (cases) |case| {
        for (case.values, 1..) |expected, tenth| {
            const progress = @as(f32, @floatFromInt(tenth)) / 10;
            try std.testing.expectApproxEqAbs(expected, case.curve.at(progress), 0.001);
        }
    }
}

test "a curve starts at 0 and ends at 1" {
    const overshooting: Bezier = .{ .x1 = 0.3, .y1 = -0.6, .x2 = 0.7, .y2 = 1.6 };
    for (presets ++ [_]Bezier{overshooting}) |curve| {
        try std.testing.expectEqual(@as(f32, 0), curve.at(0));
        try std.testing.expectEqual(@as(f32, 1), curve.at(1));
        try std.testing.expectEqual(@as(f32, 0), curve.at(-0.5));
        try std.testing.expectEqual(@as(f32, 1), curve.at(1.5));
        // Just inside the ends, it is close to them.
        try std.testing.expectApproxEqAbs(@as(f32, 0), curve.at(1e-5), 0.001);
        try std.testing.expectApproxEqAbs(@as(f32, 1), curve.at(1 - 1e-5), 0.001);
    }
}

test "a preset never moves backward" {
    for (presets) |curve| {
        var previous: f32 = 0;
        for (0..1001) |i| {
            const value = curve.at(@as(f32, @floatFromInt(i)) / 1000);
            try std.testing.expect(value >= previous - 1e-5);
            previous = value;
        }
    }
}

test solve {
    // Every pair of control points on a grid, with the upright and the flat
    // ones among them, and the curve's x restated in double precision.
    const steps = 10;
    for (0..steps + 1) |i| {
        for (0..steps + 1) |j| {
            const curve: Bezier = .{
                .x1 = @as(f32, @floatFromInt(i)) / steps,
                .y1 = 0,
                .x2 = @as(f32, @floatFromInt(j)) / steps,
                .y2 = 1,
            };
            for (1..500) |k| {
                const progress = @as(f32, @floatFromInt(k)) / 500;
                const s: f64 = curve.solve(progress);
                try std.testing.expect(s >= 0);
                try std.testing.expect(s <= 1);
                const found = 3 * (1 - s) * (1 - s) * s * curve.x1 + 3 * (1 - s) * s * s * curve.x2 + s * s * s;
                // The answer is within `tolerance` as an `f32` sees it, and
                // rounding in that check accounts for the rest.
                try std.testing.expectApproxEqAbs(@as(f64, progress), found, 2 * tolerance);
            }
        }
    }
}

test slope {
    try std.testing.expectApproxEqAbs(@as(f32, 0.4), ease.slope(0), 1e-6);
    try std.testing.expectEqual(@as(f32, 0), ease_in.slope(0));
    try std.testing.expectApproxEqAbs(@as(f32, 1.0 / 0.58), ease_out.slope(0), 1e-5);
    try std.testing.expectEqual(@as(f32, 0), ease_out.slope(1));
    try std.testing.expectEqual(@as(f32, 1), linear.slope(0));
    try std.testing.expectEqual(@as(f32, 1), linear.slope(1));
    // A curve that leaves straight up has no finite slope there.
    try std.testing.expectEqual(@as(f32, 0), (Bezier{ .x1 = 0, .y1 = 0.5, .x2 = 0.5, .y2 = 1 }).slope(0));

    // Inside the curve the slope is the rate at which `at` changes.
    const h = 1e-3;
    for (presets) |curve| {
        for (1..20) |i| {
            const progress = @as(f32, @floatFromInt(i)) / 20;
            const measured = (curve.at(progress + h) - curve.at(progress - h)) / (2 * h);
            try std.testing.expectApproxEqAbs(measured, curve.slope(progress), 0.01);
        }
    }
}
