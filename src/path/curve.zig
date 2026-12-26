//! The curves that a path is made of: the point and the direction at each
//! place along one, and how many lines follow it closely enough.

const std = @import("std");
const geometry = @import("../geometry.zig");
const Point = geometry.Point;

/// How far a curve bends: the length of the second difference of three
/// points along its control polygon.
pub fn secondDifference(a: Point, b: Point, c: Point) f32 {
    return std.math.hypot(a.x - 2 * b.x + c.x, a.y - 2 * b.y + c.y);
}

/// How many lines follow a curve within `tolerance`, when its chords stray
/// by at most `bend` divided by the square of their count.
pub fn pieces(bend: f32, tolerance: f32) usize {
    const count = @ceil(@sqrt(bend / @max(tolerance, 1e-6)));
    return @intFromFloat(std.math.clamp(count, 1, 1024));
}

/// `pieces` of the quadratic curve from `p0` to `p2`.
pub fn quadPieces(p0: Point, p1: Point, p2: Point, tolerance: f32) usize {
    return pieces(secondDifference(p0, p1, p2) / 4, tolerance);
}

/// `pieces` of the cubic curve from `p0` to `p3`.
pub fn cubicPieces(p0: Point, p1: Point, p2: Point, p3: Point, tolerance: f32) usize {
    const bend = @max(secondDifference(p0, p1, p2), secondDifference(p1, p2, p3));
    return pieces(bend * 3 / 4, tolerance);
}

/// The point at `t`, from 0 to 1, of the quadratic curve from `p0` to `p2`.
pub fn quadAt(p0: Point, p1: Point, p2: Point, t: f32) Point {
    const u = 1 - t;
    return .{
        .x = u * u * p0.x + 2 * u * t * p1.x + t * t * p2.x,
        .y = u * u * p0.y + 2 * u * t * p1.y + t * t * p2.y,
    };
}

/// The point at `t`, from 0 to 1, of the cubic curve from `p0` to `p3`.
pub fn cubicAt(p0: Point, p1: Point, p2: Point, p3: Point, t: f32) Point {
    const u = 1 - t;
    const a = u * u * u;
    const b = 3 * u * u * t;
    const c = 3 * u * t * t;
    const d = t * t * t;
    return .{
        .x = a * p0.x + b * p1.x + c * p2.x + d * p3.x,
        .y = a * p0.y + b * p1.y + c * p2.y + d * p3.y,
    };
}

/// An ellipse turned by an angle, to walk along by its parameter.
pub const Ellipse = struct {
    cx: f32,
    cy: f32,
    rx: f32,
    ry: f32,
    cos_phi: f32 = 1,
    sin_phi: f32 = 0,

    pub fn point(e: Ellipse, angle: f32) Point {
        const x = e.rx * @cos(angle);
        const y = e.ry * @sin(angle);
        return .{ .x = e.cx + x * e.cos_phi - y * e.sin_phi, .y = e.cy + x * e.sin_phi + y * e.cos_phi };
    }

    /// How the point moves as the angle grows.
    pub fn tangent(e: Ellipse, angle: f32) Point {
        const x = -e.rx * @sin(angle);
        const y = e.ry * @cos(angle);
        return .{ .x = x * e.cos_phi - y * e.sin_phi, .y = x * e.sin_phi + y * e.cos_phi };
    }
};

/// A part of an ellipse, from the parameter `start` through `sweep`, which
/// is below zero for a part that goes counterclockwise on the screen.
pub const Arc = struct {
    ellipse: Ellipse,
    start: f32,
    sweep: f32,

    /// The arc that SVG's `A` command draws from `from` to `to`: `radii`
    /// before the ellipse turns `degrees` clockwise, the larger arc when
    /// `is_large`, and clockwise when `is_clockwise`. Radii too small to
    /// reach `to` grow until they do. Null where the command draws a line or
    /// nothing. Follows SVG's implementation notes, section B.2.4.
    pub fn between(from: Point, radii: geometry.Size, degrees: f32, is_large: bool, is_clockwise: bool, to: Point) ?Arc {
        if (from.x == to.x and from.y == to.y) return null;
        var rx = @abs(radii.w);
        var ry = @abs(radii.h);
        if (rx == 0 or ry == 0) return null;

        const phi = std.math.degreesToRadians(degrees);
        const cos_phi = @cos(phi);
        const sin_phi = @sin(phi);
        const half_x = (from.x - to.x) / 2;
        const half_y = (from.y - to.y) / 2;
        const x1 = cos_phi * half_x + sin_phi * half_y;
        const y1 = -sin_phi * half_x + cos_phi * half_y;
        const lambda = (x1 * x1) / (rx * rx) + (y1 * y1) / (ry * ry);
        if (lambda > 1) {
            rx *= @sqrt(lambda);
            ry *= @sqrt(lambda);
        }
        const numerator = rx * rx * ry * ry - rx * rx * y1 * y1 - ry * ry * x1 * x1;
        const denominator = rx * rx * y1 * y1 + ry * ry * x1 * x1;
        var factor = @sqrt(@max(0, numerator / denominator));
        if (is_large == is_clockwise) factor = -factor;
        const cx1 = factor * rx * y1 / ry;
        const cy1 = -factor * ry * x1 / rx;
        const start = std.math.atan2((y1 - cy1) / ry, (x1 - cx1) / rx);
        var sweep = std.math.atan2((-y1 - cy1) / ry, (-x1 - cx1) / rx) - start;
        if (is_clockwise and sweep < 0) sweep += std.math.tau;
        if (!is_clockwise and sweep > 0) sweep -= std.math.tau;
        return .{
            .ellipse = .{
                .cx = cos_phi * cx1 - sin_phi * cy1 + (from.x + to.x) / 2,
                .cy = sin_phi * cx1 + cos_phi * cy1 + (from.y + to.y) / 2,
                .rx = rx,
                .ry = ry,
                .cos_phi = cos_phi,
                .sin_phi = sin_phi,
            },
            .start = start,
            .sweep = sweep,
        };
    }

    /// The point at `t`, from 0 to 1.
    pub fn at(arc: Arc, t: f32) Point {
        return arc.ellipse.point(arc.start + arc.sweep * t);
    }

    /// `pieces` of the arc: a chord across an angle `a` of a circle strays
    /// by the radius times `a` squared over eight.
    pub fn count(arc: Arc, tolerance: f32) usize {
        return pieces(@max(arc.ellipse.rx, arc.ellipse.ry) * arc.sweep * arc.sweep / 8, tolerance);
    }
};

const testing = std.testing;

test Arc {
    // A quarter of a circle about (10, 0), clockwise from its left end.
    const arc = Arc.between(.{}, .{ .w = 10, .h = 10 }, 0, false, true, .{ .x = 10, .y = -10 }).?;
    try testing.expectApproxEqAbs(10, arc.ellipse.cx, 1e-4);
    try testing.expectApproxEqAbs(0, arc.ellipse.cy, 1e-4);
    try testing.expectApproxEqAbs(std.math.pi / 2.0, arc.sweep, 1e-4);
    const middle = arc.at(0.5);
    try testing.expectApproxEqAbs(10, std.math.hypot(middle.x - 10, middle.y), 1e-4);
    // Its chords stay within the tolerance.
    const lines = arc.count(0.01);
    const chord = arc.at(1 / @as(f32, @floatFromInt(lines)));
    try testing.expect(10 - std.math.hypot(chord.x / 2 - 10, chord.y / 2) <= 0.011);
    try testing.expectEqual(null, Arc.between(.{}, .{ .w = 0, .h = 5 }, 0, false, true, .{ .x = 1 }));
}
