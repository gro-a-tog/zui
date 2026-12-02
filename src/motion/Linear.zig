//! A linear easing, as css-easing-2 §2.1 defines `linear()`: control points
//! that each pair a part of the time with a part of the change, joined by
//! straight lines. `linear(0, 0.25 75%, 1)` spends three quarters of the
//! time on the first quarter of the change.
//!
//! The points are borrowed: a constant in Zig points at an array the
//! compiler keeps, and a sheet read at run time keeps its points as long as
//! it keeps the rules that name them.
//!
//! Modelled on `std.math.big.int.Const`, a value over a slice that its
//! owner keeps, with the math done by methods that read the slice.

const std = @import("std");
const assert = std.debug.assert;
const Linear = @This();

/// The control points, by their `input` in order, none of which is missing
/// once `canonicalize` has run. At least one.
points: []const Point,

/// One control point.
pub const Point = struct {
    /// The part of the time, from 0 to 1 for the percentages a sheet
    /// writes, or `missing` before `canonicalize`.
    input: f32,
    /// The part of the change. Outside 0 to 1 the easing overshoots.
    output: f32,

    /// The input of a point that names no percentage.
    pub const missing = std.math.nan(f32);
};

/// Gives each point of `points` the input that css-easing-2 §2.1, "linear()
/// canonicalization", gives it: the first 0 and the last 1 when they name
/// none, an input below one before it raised to the largest before it, and
/// each run of points that name none spread evenly between the points on
/// either side.
pub fn canonicalize(points: []Point) void {
    if (points.len == 0) return;
    if (std.math.isNan(points[0].input)) points[0].input = 0;
    const last = points.len - 1;
    if (std.math.isNan(points[last].input)) points[last].input = 1;
    var top = -std.math.inf(f32);
    for (points) |*point| {
        if (std.math.isNan(point.input)) continue;
        point.input = @max(point.input, top);
        top = point.input;
    }
    var before: usize = 0;
    for (points[1..], 1..) |point, i| {
        if (std.math.isNan(point.input)) continue;
        const gap = i - before;
        if (gap > 1) {
            const from = points[before].input;
            const step = (point.input - from) / @as(f32, @floatFromInt(gap));
            for (points[before + 1 .. i], 1..) |*between, k| between.input = from + step * @as(f32, @floatFromInt(k));
        }
        before = i;
    }
}

/// The change that has happened when `progress` of the time has passed, as
/// css-easing-2 §2.1.2, "calculate linear easing output progress", finds
/// it: the output of the last point at `progress`, or the line through the
/// two points around it, or through the first two or the last two outside
/// them. Unlike the other easings it need not be 0 at 0 or 1 at 1.
pub fn at(linear: Linear, progress: f32) f32 {
    const points = linear.points;
    assert(points.len >= 1);
    if (points.len == 1) return points[0].output;
    var a: usize = 0;
    var b: usize = 1;
    if (progress < points[0].input) {
        if (points[0].input == points[1].input) return points[0].output;
    } else if (progress > points[points.len - 1].input) {
        a = points.len - 2;
        b = points.len - 1;
        if (points[a].input == points[b].input) return points[b].output;
    } else {
        var i = points.len;
        while (i > 0) {
            i -= 1;
            if (points[i].input == progress) return points[i].output;
            if (points[i].input < progress) break;
        }
        a = i;
        b = i + 1;
    }
    const from = points[a];
    const to = points[b];
    return from.output + (progress - from.input) / (to.input - from.input) * (to.output - from.output);
}

/// How fast the change happens at `progress`: the slope of the line `at`
/// reads there, and 0 where two points share an input.
pub fn slope(linear: Linear, progress: f32) f32 {
    const points = linear.points;
    if (points.len < 2) return 0;
    var a: usize = 0;
    if (progress >= points[points.len - 1].input) {
        a = points.len - 2;
    } else {
        for (points[0 .. points.len - 1], 0..) |point, i| {
            if (point.input <= progress) a = i;
        }
    }
    const span = points[a + 1].input - points[a].input;
    if (span == 0) return 0;
    return (points[a + 1].output - points[a].output) / span;
}

const testing = std.testing;
const missing = Point.missing;

fn expectInputs(expected: []const f32, points: []const Point) !void {
    for (expected, points) |input, point| try testing.expectApproxEqAbs(input, point.input, 1e-6);
}

test "canonicalize gives the ends their inputs, raises one below those before it, and spreads the rest" {
    // css-easing-2 §2.1.1's examples, as they serialize.
    var spread = [_]Point{ .{ .input = missing, .output = 0 }, .{ .input = missing, .output = 0.25 }, .{ .input = missing, .output = 1 } };
    canonicalize(&spread);
    try expectInputs(&.{ 0, 0.5, 1 }, &spread);
    var raised = [_]Point{ .{ .input = 0.2, .output = 0 }, .{ .input = 0.1, .output = 0.5 }, .{ .input = missing, .output = 1 } };
    canonicalize(&raised);
    try expectInputs(&.{ 0.2, 0.2, 1 }, &raised);
    var held = [_]Point{ .{ .input = missing, .output = 0 }, .{ .input = 0.25, .output = 0.25 }, .{ .input = 0.75, .output = 0.25 }, .{ .input = missing, .output = 1 } };
    canonicalize(&held);
    try expectInputs(&.{ 0, 0.25, 0.75, 1 }, &held);
    var run = [_]Point{ .{ .input = missing, .output = 0 }, .{ .input = missing, .output = 0 }, .{ .input = missing, .output = 0 }, .{ .input = 0.9, .output = 1 }, .{ .input = missing, .output = 1 } };
    canonicalize(&run);
    try expectInputs(&.{ 0, 0.3, 0.6, 0.9, 1 }, &run);
}

test "at follows the lines between the points, and the lines past the ends" {
    // linear(0, 0.25 75%, 1): a quarter of the change in three quarters of
    // the time, and the rest in the last quarter.
    const slow: Linear = .{ .points = &.{ .{ .input = 0, .output = 0 }, .{ .input = 0.75, .output = 0.25 }, .{ .input = 1, .output = 1 } } };
    try testing.expectEqual(@as(f32, 0), slow.at(0));
    try testing.expectApproxEqAbs(@as(f32, 0.125), slow.at(0.375), 1e-6);
    try testing.expectEqual(@as(f32, 0.25), slow.at(0.75));
    try testing.expectApproxEqAbs(@as(f32, 0.625), slow.at(0.875), 1e-6);
    try testing.expectEqual(@as(f32, 1), slow.at(1));
    try testing.expectApproxEqAbs(@as(f32, 1.0 / 3.0), slow.slope(0.5), 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 3), slow.slope(0.9), 1e-6);
    // Past the last point, along the line through the last two.
    try testing.expectApproxEqAbs(@as(f32, 1.3), slow.at(1.1), 1e-5);
    try testing.expectApproxEqAbs(@as(f32, -1.0 / 30.0), slow.at(-0.1), 1e-6);

    // Two points at one input jump there, and the later one holds at it.
    const jump: Linear = .{ .points = &.{ .{ .input = 0, .output = 0 }, .{ .input = 0.5, .output = 0 }, .{ .input = 0.5, .output = 1 }, .{ .input = 1, .output = 1 } } };
    try testing.expectEqual(@as(f32, 0), jump.at(0.25));
    try testing.expectEqual(@as(f32, 1), jump.at(0.5));
    try testing.expectEqual(@as(f32, 1), jump.at(0.75));
    try testing.expectEqual(@as(f32, 0), jump.slope(0.5));

    const one: Linear = .{ .points = &.{.{ .input = 0, .output = 0.5 }} };
    try testing.expectEqual(@as(f32, 0.5), one.at(0.9));
}
