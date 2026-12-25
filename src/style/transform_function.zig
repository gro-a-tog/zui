//! The functions of a CSS `transform` list in any order, which
//! `style.Transforms` cannot hold, and how a motion moves one list to
//! another. A tagged union whose functions switch on the tag, as
//! std/json/dynamic.zig has.

const std = @import("std");
const geometry = @import("../geometry.zig");
const motion = @import("../motion.zig");
const space = @import("../space.zig");
const style = @import("../style.zig");
const Mat4 = space.Mat4;
const lerp = motion.interpolate.lerp;

/// A transform function, by the primitive it derives from (css-transforms-1
/// §transform-primitives): `rotateX()` is a turn about x.
pub const TransformFunction = union(enum) {
    translate: style.Translate,
    rotate: style.Rotate,
    scale: style.Scale,
    skew: Skew,
    skew_x: Skew,
    skew_y: Skew,
    /// One over the distance of `perspective()`, 0 for `none`.
    perspective: f32,
    matrix: Mat4,

    /// The angles of a skew along x and along y, in degrees.
    pub const Skew = struct { along_x: f32 = 0, along_y: f32 = 0 };

    /// The matrix of the function for a reference box of `size`.
    pub fn matrixIn(function: TransformFunction, size: geometry.Size) Mat4 {
        switch (function) {
            .translate => |translate| return .translation(translate.vector(size)),
            .rotate => |rotate| return rotate.matrix(),
            .scale => |scale| return .scaling(.{ .x = scale.x, .y = scale.y, .z = scale.z }),
            .skew, .skew_x, .skew_y => |skew| {
                var m: Mat4 = .identity;
                m.r0.y = @tan(std.math.degreesToRadians(skew.along_x));
                m.r1.x = @tan(std.math.degreesToRadians(skew.along_y));
                return m;
            },
            .perspective => |inverse| {
                var m: Mat4 = .identity;
                m.r3.z = -inverse;
                return m;
            },
            .matrix => |m| return m,
        }
    }

    /// The function of the kind of `function` that moves nothing.
    fn still(function: TransformFunction) TransformFunction {
        return switch (function) {
            .translate => .{ .translate = .{} },
            .rotate => |rotate| .{ .rotate = .{ .axis = rotate.axis } },
            .scale => .{ .scale = .{} },
            inline .skew, .skew_x, .skew_y => |_, tag| @unionInit(TransformFunction, @tagName(tag), .{}),
            .perspective => .{ .perspective = 0 },
            .matrix => .{ .matrix = .identity },
        };
    }

    /// The matrix `t` of the way from `a` to `b`, which are of one kind
    /// (css-transforms-2 §interpolation-of-transform-functions).
    fn between(a: TransformFunction, b: TransformFunction, size: geometry.Size, t: f32) Mat4 {
        const mixed: TransformFunction = switch (a) {
            .rotate => |from| mixed: {
                const to = b.rotate;
                const has_one_axis = from.angle == 0 or to.angle == 0 or from.axis.normalized().innerProd(to.axis.normalized()) > 1 - 1e-6;
                if (!has_one_axis) return betweenMatrices(from.matrix(), to.matrix(), t);
                break :mixed .{ .rotate = .{ .axis = if (to.angle == 0) from.axis else to.axis, .angle = lerp(f32, from.angle, to.angle, t) } };
            },
            .matrix => |from| return betweenMatrices(from, b.matrix, t),
            inline else => |from, tag| @unionInit(TransformFunction, @tagName(tag), lerp(@TypeOf(from), from, @field(b, @tagName(tag)), t)),
        };
        return mixed.matrixIn(size);
    }
};

/// The matrix of `list` for a reference box of `size`, its first function
/// applied last.
pub fn matrixOf(list: []const TransformFunction, size: geometry.Size) Mat4 {
    var result: Mat4 = .identity;
    for (list) |function| result = result.times(function.matrixIn(size));
    return result;
}

/// The matrix `t` of the way from the list `from` to the list `to`. Their
/// functions move one by one, the shorter list padded with functions that
/// move nothing, up to the first two of different kinds, and what is left of
/// both from there as matrices (css-transforms-2
/// §interpolation-of-transforms).
pub noinline fn between(from: []const TransformFunction, to: []const TransformFunction, size: geometry.Size, t: f32) Mat4 {
    var result: Mat4 = .identity;
    for (0..@max(from.len, to.len)) |i| {
        const a = if (i < from.len) from[i] else to[i].still();
        const b = if (i < to.len) to[i] else from[i].still();
        if (std.meta.activeTag(a) != std.meta.activeTag(b)) return result.times(betweenMatrices(matrixOf(from[i..], size), matrixOf(to[i..], size), t));
        result = result.times(a.between(b, size, t));
    }
    return result;
}

/// The matrix `t` of the way between two, or the nearer one when one of them
/// cannot be decomposed.
fn betweenMatrices(from: Mat4, to: Mat4, t: f32) Mat4 {
    const way = motion.matrix.Between.init(from, to) orelse return if (t < 0.5) from else to;
    return way.at(t);
}

const testing = std.testing;

fn expectMatrix(expected: Mat4, actual: Mat4) !void {
    inline for (.{ "r0", "r1", "r2", "r3" }) |row| {
        inline for (.{ "x", "y", "z", "w" }) |column| {
            try testing.expectApproxEqAbs(@field(@field(expected, row), column), @field(@field(actual, row), column), 1e-4);
        }
    }
}

test "lists of the same functions move one by one, along the arc of an orbit (css-transforms-2 §interpolation-of-transforms)" {
    const size: geometry.Size = .{ .w = 100, .h = 50 };
    const from = [_]TransformFunction{ .{ .rotate = .{} }, .{ .translate = .{ .x = .share(1) } }, .{ .skew_x = .{} } };
    const to = [_]TransformFunction{ .{ .rotate = .{ .angle = 360 } }, .{ .translate = .{ .x = .share(1) } }, .{ .skew_x = .{ .along_x = 90 } } };
    try expectMatrix(matrixOf(&.{ .{ .rotate = .{ .angle = 90 } }, .{ .translate = .{ .x = .pixels(100) } }, .{ .skew_x = .{ .along_x = 22.5 } } }, size), between(&from, &to, size, 0.25));
    try expectMatrix(matrixOf(&from, size), between(&from, &to, size, 0));
}

test "a shorter list is padded, and past the first two functions of different kinds the rest moves as matrices" {
    const size: geometry.Size = .{ .w = 100, .h = 50 };
    const whole = [_]TransformFunction{ .{ .perspective = 1.0 / 400.0 }, .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 80 } }, .{ .scale = .{ .x = 3, .y = 1, .z = 1 } } };
    const half = [_]TransformFunction{ .{ .perspective = 1.0 / 800.0 }, .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 40 } }, .{ .scale = .{ .x = 2, .y = 1, .z = 1 } } };
    try expectMatrix(matrixOf(&half, size), between(&whole, &.{}, size, 0.5));
    try expectMatrix(matrixOf(&half, size), between(&.{}, &whole, size, 0.5));
    // The turns pair, and a scale moves to a translation as matrices do.
    const from = [_]TransformFunction{ .{ .rotate = .{} }, .{ .scale = .{ .x = 3, .y = 3, .z = 1 } } };
    const to = [_]TransformFunction{ .{ .rotate = .{ .angle = 360 } }, .{ .translate = .{ .x = .pixels(40) } } };
    try expectMatrix(matrixOf(&.{ .{ .rotate = .{ .angle = 180 } }, .{ .translate = .{ .x = .pixels(20) } }, .{ .scale = .{ .x = 2, .y = 2, .z = 1 } } }, size), between(&from, &to, size, 0.5));
}

test "turns about two axes move as one turn, and a matrix that cannot be decomposed jumps half way" {
    const size: geometry.Size = .{ .w = 10, .h = 10 };
    const about_x: TransformFunction = .{ .rotate = .{ .axis = .{ .x = 1, .y = 0, .z = 0 }, .angle = 90 } };
    const about_y: TransformFunction = .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 90 } };
    // Between the two quaternions, the turn about the axis half way.
    const turned = (style.Rotate{ .axis = .{ .x = 1, .y = 1, .z = 0 }, .angle = 70.528779 }).matrix();
    try expectMatrix(turned, between(&.{about_x}, &.{about_y}, size, 0.5));
    const flat: TransformFunction = .{ .matrix = .scaling(.{ .x = 0, .y = 1, .z = 1 }) };
    const still: TransformFunction = .{ .matrix = .identity };
    try expectMatrix(.identity, between(&.{still}, &.{flat}, size, 0.4));
    try expectMatrix(flat.matrix, between(&.{still}, &.{flat}, size, 0.6));
}
