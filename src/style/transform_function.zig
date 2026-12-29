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
    pub fn matrixIn(function: *const TransformFunction, size: geometry.Size) Mat4 {
        switch (function.*) {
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

    /// Sets its shares to what they come to in a reference box of `size`.
    pub fn resolve(function: *TransformFunction, size: geometry.Size) void {
        if (function.* != .translate) return;
        const vector = function.translate.vector(size);
        function.translate = .{ .x = .pixels(vector.x), .y = .pixels(vector.y), .z = vector.z };
    }

    /// The function `t` of the way from `a` to `b`, which are of one kind, for
    /// a reference box of `size` (css-transforms-2
    /// §interpolation-of-transform-functions).
    fn mix(a: TransformFunction, b: TransformFunction, t: f32, size: geometry.Size) TransformFunction {
        switch (a) {
            .translate => |from| {
                const to = b.translate;
                if (from.calculated != null or to.calculated != null) {
                    @branchHint(.cold);
                    return .{ .translate = calculatedBetween(from, to, t, size) };
                }
                return .{ .translate = .{
                    .x = lerp(style.Distance, from.x, to.x, t),
                    .y = lerp(style.Distance, from.y, to.y, t),
                    .z = lerp(f32, from.z, to.z, t),
                } };
            },
            .rotate => |from| {
                const to = b.rotate;
                if (from.angle == 0 or to.angle == 0 or from.axis.normalized().innerProd(to.axis.normalized()) > 1 - 1e-6) {
                    return .{ .rotate = .{ .axis = if (to.angle == 0) from.axis else to.axis, .angle = lerp(f32, from.angle, to.angle, t) } };
                }
                // A quaternion's turn is half its angle long.
                const turn = quaternionOf(from).slerp(quaternionOf(to), t).log();
                return .{ .rotate = .{ .axis = turn, .angle = std.math.radiansToDegrees(2 * turn.mag()) } };
            },
            .matrix => |from| return .{ .matrix = betweenMatrices(from, b.matrix, t) },
            inline else => |from, tag| return @unionInit(TransformFunction, @tagName(tag), lerp(@TypeOf(from), from, @field(b, @tagName(tag)), t)),
        }
    }

    /// `value` accumulated on `under`, which are of one kind, for a reference
    /// box of `size`: their numbers add, a scale adds what it is past 1, and a
    /// matrix that cannot be decomposed replaces (css-transforms-2
    /// §combining-transform-lists).
    fn accumulated(under: TransformFunction, value: TransformFunction, size: geometry.Size) TransformFunction {
        switch (under) {
            .translate => |from| {
                const sum = from.vector(size).plus(value.translate.vector(size));
                return .{ .translate = .{ .x = .pixels(sum.x), .y = .pixels(sum.y), .z = sum.z } };
            },
            .rotate => |from| {
                const to = value.rotate;
                if (from.angle == 0 or to.angle == 0 or from.axis.normalized().innerProd(to.axis.normalized()) > 1 - 1e-6) {
                    return .{ .rotate = .{ .axis = if (to.angle == 0) from.axis else to.axis, .angle = from.angle + to.angle } };
                }
                const turn = quaternionOf(from).times(quaternionOf(to)).log();
                return .{ .rotate = .{ .axis = turn, .angle = std.math.radiansToDegrees(2 * turn.mag()) } };
            },
            .scale => |from| return .{ .scale = .{ .x = from.x + value.scale.x - 1, .y = from.y + value.scale.y - 1, .z = from.z + value.scale.z - 1 } },
            inline .skew, .skew_x, .skew_y => |from, tag| {
                const to = @field(value, @tagName(tag));
                return @unionInit(TransformFunction, @tagName(tag), .{ .along_x = from.along_x + to.along_x, .along_y = from.along_y + to.along_y });
            },
            .perspective => |from| return .{ .perspective = from + value.perspective },
            .matrix => |from| {
                const a = motion.matrix.decompose(from) orelse return value;
                const b = motion.matrix.decompose(value.matrix) orelse return value;
                return .{ .matrix = motion.matrix.recompose(motion.matrix.accumulate(a, b)) };
            },
        }
    }

    /// The translation `t` of the way between two of which a function gives one,
    /// in a reference box of `size`.
    noinline fn calculatedBetween(from: style.Translate, to: style.Translate, t: f32, size: geometry.Size) style.Translate {
        const a = from.vector(size);
        const b = to.vector(size);
        return .{ .x = .pixels(lerp(f32, a.x, b.x, t)), .y = .pixels(lerp(f32, a.y, b.y, t)), .z = lerp(f32, a.z, b.z, t) };
    }

    fn quaternionOf(rotate: style.Rotate) motion.matrix.Quaternion {
        return .exp(rotate.axis.normalized().scaled(std.math.degreesToRadians(rotate.angle) / 2));
    }
};

/// The matrix of `list` for a reference box of `size`, its first function
/// applied last.
pub fn matrixOf(list: []const TransformFunction, size: geometry.Size) Mat4 {
    var result: Mat4 = .identity;
    for (list) |*function| result = result.times(function.matrixIn(size));
    return result;
}

/// The way from one list to another for a reference box of `size`. Their
/// functions move one by one, the shorter list padded with functions that
/// move nothing, up to the first two of different kinds, and what is left of
/// both from there as matrices (css-transforms-2
/// §interpolation-of-transforms).
pub const Between = struct {
    from: []const TransformFunction,
    to: []const TransformFunction,
    size: geometry.Size,

    /// The matrix `t` of the way.
    pub noinline fn at(between: Between, t: f32) Mat4 {
        var result: Mat4 = .identity;
        var pairs: Pairs = .{ .between = between };
        while (pairs.next()) |pair| {
            const function = pair[0].mix(pair[1], t, between.size);
            result = result.times(function.matrixIn(between.size));
        }
        return result;
    }

    /// The functions `t` of the way, in `buffer`, which holds as many as
    /// the longer list.
    pub fn functionsAt(between: Between, t: f32, buffer: []TransformFunction) []TransformFunction {
        var pairs: Pairs = .{ .between = between };
        var len: usize = 0;
        while (pairs.next()) |pair| : (len += 1) buffer[len] = pair[0].mix(pair[1], t, between.size);
        return buffer[0..len];
    }

    /// `to` accumulated on `from`, in `buffer`, which holds as many functions as
    /// the longer list.
    pub fn accumulate(between: Between, buffer: []TransformFunction) []TransformFunction {
        var pairs: Pairs = .{ .between = between };
        var len: usize = 0;
        while (pairs.next()) |pair| : (len += 1) buffer[len] = pair[0].accumulated(pair[1], between.size);
        return buffer[0..len];
    }

    /// Whether every step of the way moves, which no matrix does that cannot
    /// be decomposed.
    pub fn isContinuous(between: Between) bool {
        var pairs: Pairs = .{ .between = between };
        while (pairs.next()) |pair| {
            if (pair[0] == .matrix and motion.matrix.Between.init(pair[0].matrix, pair[1].matrix) == null) return false;
        }
        return true;
    }
};

/// Iterates over the pairs of functions that move together.
const Pairs = struct {
    between: Between,
    index: usize = 0,

    fn next(pairs: *Pairs) ?[2]TransformFunction {
        const from = pairs.between.from;
        const to = pairs.between.to;
        const i = pairs.index;
        if (i >= @max(from.len, to.len)) return null;
        pairs.index += 1;
        const a = if (i < from.len) from[i] else to[i].still();
        const b = if (i < to.len) to[i] else from[i].still();
        if (std.meta.activeTag(a) == std.meta.activeTag(b)) return .{ a, b };
        pairs.index = std.math.maxInt(usize);
        return .{ .{ .matrix = matrixOf(from[i..], pairs.between.size) }, .{ .matrix = matrixOf(to[i..], pairs.between.size) } };
    }
};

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
    try expectMatrix(matrixOf(&.{ .{ .rotate = .{ .angle = 90 } }, .{ .translate = .{ .x = .pixels(100) } }, .{ .skew_x = .{ .along_x = 22.5 } } }, size), (Between{ .from = &from, .to = &to, .size = size }).at(0.25));
    try expectMatrix(matrixOf(&from, size), (Between{ .from = &from, .to = &to, .size = size }).at(0));
}

test "a shorter list is padded, and past the first two functions of different kinds the rest moves as matrices" {
    const size: geometry.Size = .{ .w = 100, .h = 50 };
    const whole = [_]TransformFunction{ .{ .perspective = 1.0 / 400.0 }, .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 80 } }, .{ .scale = .{ .x = 3, .y = 1, .z = 1 } } };
    const half = [_]TransformFunction{ .{ .perspective = 1.0 / 800.0 }, .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 40 } }, .{ .scale = .{ .x = 2, .y = 1, .z = 1 } } };
    try expectMatrix(matrixOf(&half, size), (Between{ .from = &whole, .to = &.{}, .size = size }).at(0.5));
    try expectMatrix(matrixOf(&half, size), (Between{ .from = &.{}, .to = &whole, .size = size }).at(0.5));
    // The turns pair, and a scale moves to a translation as matrices do.
    const from = [_]TransformFunction{ .{ .rotate = .{} }, .{ .scale = .{ .x = 3, .y = 3, .z = 1 } } };
    const to = [_]TransformFunction{ .{ .rotate = .{ .angle = 360 } }, .{ .translate = .{ .x = .pixels(40) } } };
    try expectMatrix(matrixOf(&.{ .{ .rotate = .{ .angle = 180 } }, .{ .translate = .{ .x = .pixels(20) } }, .{ .scale = .{ .x = 2, .y = 2, .z = 1 } } }, size), (Between{ .from = &from, .to = &to, .size = size }).at(0.5));
}

test "turns about two axes move as one turn, and a matrix that cannot be decomposed jumps half way" {
    const size: geometry.Size = .{ .w = 10, .h = 10 };
    const about_x: TransformFunction = .{ .rotate = .{ .axis = .{ .x = 1, .y = 0, .z = 0 }, .angle = 90 } };
    const about_y: TransformFunction = .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 90 } };
    // Between the two quaternions, the turn about the axis half way.
    const turned = (style.Rotate{ .axis = .{ .x = 1, .y = 1, .z = 0 }, .angle = 70.528779 }).matrix();
    try expectMatrix(turned, (Between{ .from = &.{about_x}, .to = &.{about_y}, .size = size }).at(0.5));
    const flat: TransformFunction = .{ .matrix = .scaling(.{ .x = 0, .y = 1, .z = 1 }) };
    const still: TransformFunction = .{ .matrix = .identity };
    try expectMatrix(.identity, (Between{ .from = &.{still}, .to = &.{flat}, .size = size }).at(0.4));
    try expectMatrix(flat.matrix, (Between{ .from = &.{still}, .to = &.{flat}, .size = size }).at(0.6));
}

test "what accumulates adds its numbers to those under it, function by function, and a matrix that cannot be decomposed replaces (css-transforms-2 §combining-transform-lists)" {
    const size: geometry.Size = .{ .w = 100, .h = 50 };
    const about_x: TransformFunction = .{ .rotate = .{ .axis = .{ .x = 1, .y = 0, .z = 0 }, .angle = 90 } };
    const about_y: TransformFunction = .{ .rotate = .{ .axis = .{ .x = 0, .y = 1, .z = 0 }, .angle = 90 } };
    const flat: TransformFunction = .{ .matrix = .scaling(.{ .x = 0, .y = 1, .z = 1 }) };
    const moved: TransformFunction = .{ .matrix = .translation(.{ .x = 7, .y = 0, .z = 0 }) };
    var buffer: [8]TransformFunction = undefined;
    const under = [_]TransformFunction{ .{ .perspective = 1.0 / 400.0 }, .{ .translate = .{ .x = .share(0.1) } }, .{ .skew = .{ .along_x = 10, .along_y = 5 } }, about_x, flat };
    const value = [_]TransformFunction{ .{ .perspective = 1.0 / 400.0 }, .{ .translate = .{ .x = .pixels(5), .z = 3 } }, .{ .skew = .{ .along_y = 5 } }, about_y, moved, .{ .scale = .{ .x = 2 } } };
    const sum = (Between{ .from = &under, .to = &value, .size = size }).accumulate(&buffer);
    const wanted = [_]TransformFunction{ .{ .perspective = 1.0 / 200.0 }, .{ .translate = .{ .x = .pixels(15), .z = 3 } }, .{ .skew = .{ .along_x = 10, .along_y = 10 } }, .{ .matrix = about_x.matrixIn(size).times(about_y.matrixIn(size)) }, moved, .{ .scale = .{ .x = 2 } } };
    try std.testing.expectEqual(wanted.len, sum.len);
    try expectMatrix(matrixOf(&wanted, size), matrixOf(sum, size));
}
