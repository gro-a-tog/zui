//! A transform on its way from one 4x4 matrix to another, as
//! css-transforms-2 interpolates two matrices: each is decomposed into a
//! translation, a scale, a skew, a perspective and a rotation, the parts
//! move, the rotation along a great arc, and the result is recomposed.
//!
//! `decompose`, `interpolate` and `recompose` follow the pseudo code of
//! css-transforms-2, "Interpolation of Matrices" (`Overview.bs`, lines 1044
//! to 1268 at csswg-drafts commit `5bed336`). The pseudo code indexes a
//! matrix by column and then row, and this reads it for zui's `Mat4`, whose
//! fields are rows that apply to a column vector. A rotation's quaternion
//! is the one that column vectors read, in both directions, so a matrix
//! decomposed and recomposed comes back as the same transform. One step
//! departs from the pseudo code: the quaternion of the rotation comes from
//! Shepperd's method, which `quaternionOf` says why.
//!
//! A transform that a body declares as a matrix, or that a sheet declares
//! as two lists whose functions differ, moves between matrices. A matrix
//! keeps no count of turns: a turn from 0 to 360 degrees ends where it
//! began and decomposes to no motion, and a half turn may go either way, as
//! the rounding of its sine says.
//!
//! `Between` is the way from one matrix to another with no time in it,
//! which a transition of CSS moves along by the output of its timing
//! function, as `motion.css.Run` times it, so that it reverses as
//! css-transitions-1 §3 says. `Transition` moves a matrix in time, and
//! carries the speed of each part over when it retargets, as
//! `motion.Transition` does for a value a program moves itself.
//!
//! Modelled on std/math/complex.zig: value types whose methods take and
//! return values.

const std = @import("std");
const Timestamp = std.Io.Timestamp;
const space = @import("../space.zig");
const interpolate_values = @import("interpolate.zig");
const transition = @import("transition.zig");
const Mat4 = space.Mat4;
const Vec3 = space.Vec3;
const Vec4 = space.Vec4;
const Timing = transition.Timing;

/// A rotation as a unit quaternion: `w` is the cosine of half the angle,
/// and `x`, `y` and `z` are the axis times its sine.
pub const Quaternion = extern struct {
    x: f32,
    y: f32,
    z: f32,
    w: f32,

    pub const identity: Quaternion = .{ .x = 0, .y = 0, .z = 0, .w = 1 };

    /// The rotation `rhs` and then `lhs`, as `Mat4.times` orders matrices.
    pub fn times(lhs: Quaternion, rhs: Quaternion) Quaternion {
        return .{
            .x = lhs.w * rhs.x + lhs.x * rhs.w + lhs.y * rhs.z - lhs.z * rhs.y,
            .y = lhs.w * rhs.y - lhs.x * rhs.z + lhs.y * rhs.w + lhs.z * rhs.x,
            .z = lhs.w * rhs.z + lhs.x * rhs.y - lhs.y * rhs.x + lhs.z * rhs.w,
            .w = lhs.w * rhs.w - lhs.x * rhs.x - lhs.y * rhs.y - lhs.z * rhs.z,
        };
    }

    /// The rotation that undoes this one.
    pub fn conjugate(q: Quaternion) Quaternion {
        return .{ .x = -q.x, .y = -q.y, .z = -q.z, .w = q.w };
    }

    pub fn innerProd(a: Quaternion, b: Quaternion) f32 {
        return @mulAdd(f32, a.x, b.x, a.y * b.y) + @mulAdd(f32, a.z, b.z, a.w * b.w);
    }

    /// The rotation about the direction of `turn` by twice its length: the
    /// exponential map, whose inverse is `log`.
    pub fn exp(turn: Vec3) Quaternion {
        const half = turn.mag();
        // sin(h) / h, from its series where the division loses its digits.
        const factor = if (half < 1e-4) 1 - half * half / 6 else @sin(half) / half;
        return .{ .x = turn.x * factor, .y = turn.y * factor, .z = turn.z * factor, .w = @cos(half) };
    }

    /// The turn whose `exp` is this unit quaternion, half its angle long,
    /// with the angle from 0 to 360 degrees as the sign of `w` says. A
    /// quaternion with no axis, at either end, gives no turn.
    pub fn log(q: Quaternion) Vec3 {
        const axis: Vec3 = .{ .x = q.x, .y = q.y, .z = q.z };
        const sine = axis.mag();
        if (sine == 0) return .zero;
        return axis.scaled(std.math.atan2(sine, q.w) / sine);
    }

    /// The rotation `t` of the way from `a` to `b` along the great arc
    /// between them, as css-transforms-2's Slerp computes it: `a` itself
    /// when the two are equal or opposite.
    pub fn slerp(a: Quaternion, b: Quaternion, t: f32) Quaternion {
        const product = std.math.clamp(a.innerProd(b), -1, 1);
        if (@abs(product) == 1) return a;
        const theta = std.math.acos(product);
        const w = @sin(t * theta) / @sqrt(1 - product * product);
        const keep = @cos(t * theta) - product * w;
        return .{
            .x = a.x * keep + b.x * w,
            .y = a.y * keep + b.y * w,
            .z = a.z * keep + b.z * w,
            .w = a.w * keep + b.w * w,
        };
    }

    /// The 3x3 rotation, as rows that apply to a column vector.
    fn rows(q: Quaternion) [3][3]f32 {
        const x = q.x;
        const y = q.y;
        const z = q.z;
        const w = q.w;
        return .{
            .{ 1 - 2 * (y * y + z * z), 2 * (x * y - z * w), 2 * (x * z + y * w) },
            .{ 2 * (x * y + z * w), 1 - 2 * (x * x + z * z), 2 * (y * z - x * w) },
            .{ 2 * (x * z - y * w), 2 * (y * z + x * w), 1 - 2 * (x * x + y * y) },
        };
    }
};

/// A matrix taken apart, as css-transforms-2 decomposes one.
pub const Decomposed = struct {
    translation: Vec3,
    scale: Vec3,
    /// The shear of x by y, of x by z and of y by z, in that order, as the
    /// pseudo code's `skew` holds them.
    skew: Vec3,
    /// The matrix's bottom row as it stands before the translation and the
    /// rest: (0, 0, 0, 1) for a matrix with no perspective.
    perspective: Vec4,
    quaternion: Quaternion,
};

/// The parts of `m`, or null when it cannot be taken apart: when its
/// corner element is zero or its upper 3x3 has no inverse. CSS then falls
/// back to a discrete animation.
pub fn decompose(m: Mat4) ?Decomposed {
    if (m.r3.w == 0) return null;
    const unit = 1 / m.r3.w;
    var a: [3][3]f32 = .{
        .{ m.r0.x * unit, m.r0.y * unit, m.r0.z * unit },
        .{ m.r1.x * unit, m.r1.y * unit, m.r1.z * unit },
        .{ m.r2.x * unit, m.r2.y * unit, m.r2.z * unit },
    };
    const translation: Vec3 = .{ .x = m.r0.w * unit, .y = m.r1.w * unit, .z = m.r2.w * unit };
    const bottom: Vec4 = .{ .x = m.r3.x * unit, .y = m.r3.y * unit, .z = m.r3.z * unit, .w = 1 };
    const det = determinant(a);
    if (det == 0) return null;

    // The bottom row is the perspective's times the upper three rows, so
    // the perspective is the bottom row times their inverse.
    var perspective: Vec4 = .{ .x = 0, .y = 0, .z = 0, .w = 1 };
    if (bottom.x != 0 or bottom.y != 0 or bottom.z != 0) {
        const inverse = adjugate(a);
        const p: Vec3 = .{
            .x = (bottom.x * inverse[0][0] + bottom.y * inverse[1][0] + bottom.z * inverse[2][0]) / det,
            .y = (bottom.x * inverse[0][1] + bottom.y * inverse[1][1] + bottom.z * inverse[2][1]) / det,
            .z = (bottom.x * inverse[0][2] + bottom.y * inverse[1][2] + bottom.z * inverse[2][2]) / det,
        };
        perspective = .{ .x = p.x, .y = p.y, .z = p.z, .w = bottom.w - p.innerProd(translation) };
    }

    // The pseudo code's `row[i]` is column i here: where the matrix takes
    // the axis i.
    var columns: [3]Vec3 = undefined;
    for (&columns, 0..) |*column, i| column.* = .{ .x = a[0][i], .y = a[1][i], .z = a[2][i] };
    var scale: Vec3 = undefined;
    var skew: Vec3 = undefined;
    scale.x = columns[0].mag();
    columns[0] = columns[0].normalized();
    skew.x = columns[0].innerProd(columns[1]);
    columns[1] = columns[1].minus(columns[0].scaled(skew.x));
    scale.y = columns[1].mag();
    columns[1] = columns[1].normalized();
    skew.x /= scale.y;
    skew.y = columns[0].innerProd(columns[2]);
    columns[2] = columns[2].minus(columns[0].scaled(skew.y));
    skew.z = columns[1].innerProd(columns[2]);
    columns[2] = columns[2].minus(columns[1].scaled(skew.z));
    scale.z = columns[2].mag();
    columns[2] = columns[2].normalized();
    skew.y /= scale.z;
    skew.z /= scale.z;
    // A matrix that mirrors space has a negative determinant, and its
    // scale and axes are negated to leave a rotation.
    if (columns[0].innerProd(cross(columns[1], columns[2])) < 0) {
        scale = scale.scaled(-1);
        for (&columns) |*column| column.* = column.scaled(-1);
    }
    for (0..3) |i| {
        a[0][i] = columns[i].x;
        a[1][i] = columns[i].y;
        a[2][i] = columns[i].z;
    }
    return .{ .translation = translation, .scale = scale, .skew = skew, .perspective = perspective, .quaternion = quaternionOf(a) };
}

/// The quaternion of rotation `r`, with `w` not negative, as the pseudo
/// code's is. The pseudo code takes each component's size from a square
/// root of a sum of the diagonal, which turns the rounding of a sum that
/// should be zero, 1e-8, into a component of 1e-4, and takes each sign from
/// a comparison that reads rounding noise when `w` is zero. Shepperd's
/// method takes only the largest component from a square root and the
/// others from sums and differences across the diagonal, so it gives the
/// pseudo code's quaternion wherever `w` is above zero, with all its digits,
/// and the half turn that `r` is where `w` is zero.
fn quaternionOf(r: [3][3]f32) Quaternion {
    const trace = r[0][0] + r[1][1] + r[2][2];
    var q: Quaternion = undefined;
    if (trace > 0) {
        const s = 2 * @sqrt(trace + 1);
        q = .{ .x = (r[2][1] - r[1][2]) / s, .y = (r[0][2] - r[2][0]) / s, .z = (r[1][0] - r[0][1]) / s, .w = 0.25 * s };
    } else if (r[0][0] > r[1][1] and r[0][0] > r[2][2]) {
        const s = 2 * @sqrt(1 + r[0][0] - r[1][1] - r[2][2]);
        q = .{ .x = 0.25 * s, .y = (r[0][1] + r[1][0]) / s, .z = (r[0][2] + r[2][0]) / s, .w = (r[2][1] - r[1][2]) / s };
    } else if (r[1][1] > r[2][2]) {
        const s = 2 * @sqrt(1 + r[1][1] - r[0][0] - r[2][2]);
        q = .{ .x = (r[0][1] + r[1][0]) / s, .y = 0.25 * s, .z = (r[1][2] + r[2][1]) / s, .w = (r[0][2] - r[2][0]) / s };
    } else {
        const s = 2 * @sqrt(1 + r[2][2] - r[0][0] - r[1][1]);
        q = .{ .x = (r[0][2] + r[2][0]) / s, .y = (r[1][2] + r[2][1]) / s, .z = 0.25 * s, .w = (r[1][0] - r[0][1]) / s };
    }
    if (q.w < 0) q = .{ .x = -q.x, .y = -q.y, .z = -q.z, .w = -q.w };
    return q;
}

/// The matrix of `parts`: the perspective after the translation, after the
/// rotation, after the skew, after the scale.
pub fn recompose(parts: Decomposed) Mat4 {
    const r = parts.quaternion.rows();
    const k = parts.skew;
    // The three shears multiplied in the pseudo code's order.
    const shear: [3][3]f32 = .{ .{ 1, k.x, k.y }, .{ 0, 1, k.z }, .{ 0, 0, 1 } };
    const s = [3]f32{ parts.scale.x, parts.scale.y, parts.scale.z };
    var a: [3][3]f32 = undefined;
    for (0..3) |i| {
        for (0..3) |j| a[i][j] = (r[i][0] * shear[0][j] + r[i][1] * shear[1][j] + r[i][2] * shear[2][j]) * s[j];
    }
    const t = parts.translation;
    const p = parts.perspective;
    return .{
        .r0 = .{ .x = a[0][0], .y = a[0][1], .z = a[0][2], .w = t.x },
        .r1 = .{ .x = a[1][0], .y = a[1][1], .z = a[1][2], .w = t.y },
        .r2 = .{ .x = a[2][0], .y = a[2][1], .z = a[2][2], .w = t.z },
        .r3 = .{
            .x = p.x * a[0][0] + p.y * a[1][0] + p.z * a[2][0],
            .y = p.x * a[0][1] + p.y * a[1][1] + p.z * a[2][1],
            .z = p.x * a[0][2] + p.y * a[1][2] + p.z * a[2][2],
            .w = p.x * t.x + p.y * t.y + p.z * t.z + p.w,
        },
    };
}

/// The parts `t` of the way from `a` to `b`, as css-transforms-2
/// interpolates decomposed matrices: each part on a straight line, and the
/// rotation by `Quaternion.slerp`.
pub fn interpolate(a: Decomposed, b: Decomposed, t: f32) Decomposed {
    const Linear = struct { translation: Vec3, scale: Vec3, skew: Vec3, perspective: Vec4 };
    const mixed = interpolate_values.lerp(
        Linear,
        .{ .translation = a.translation, .scale = a.scale, .skew = a.skew, .perspective = a.perspective },
        .{ .translation = b.translation, .scale = b.scale, .skew = b.skew, .perspective = b.perspective },
        t,
    );
    return .{
        .translation = mixed.translation,
        .scale = mixed.scale,
        .skew = mixed.skew,
        .perspective = mixed.perspective,
        .quaternion = a.quaternion.slerp(b.quaternion, t),
    };
}

/// The way from one matrix to another, as css-transforms-2 interpolates
/// two matrices, with no time in it: both decomposed once, and their parts
/// at a fraction recomposed.
pub const Between = struct {
    from: Mat4,
    to: Mat4,
    a: Decomposed,
    b: Decomposed,

    /// The way from `from` to `to`, or null when either matrix cannot be
    /// decomposed, between which CSS starts no transition.
    pub fn init(from: Mat4, to: Mat4) ?Between {
        return .{ .from = from, .to = to, .a = decompose(from) orelse return null, .b = decompose(to) orelse return null };
    }

    /// The matrix `fraction` of the way from `from` to `to`, which may lie
    /// outside them, as a timing function that swings past its end takes
    /// it. It is `from` as it was at 0 and `to` as it was at 1, so that a
    /// transition shows the matrices of its ends as they were declared.
    pub fn at(between: Between, fraction: f32) Mat4 {
        if (fraction == 0) return between.from;
        if (fraction == 1) return between.to;
        return recompose(interpolate(between.a, between.b, fraction));
    }
};

/// A transition of a transform, from one matrix to another.
///
/// It moves `Parts` with a `motion.Transition`, so it eases, springs,
/// waits out a delay and retargets as any transition does. The rotation
/// moves as a turn from `base`: a straight line from no turn to the turn
/// that reaches the target is CSS's slerp, so a transition from rest gives
/// the matrices that css-transforms-2 gives at each eased fraction.
pub const Transition = struct {
    /// The rotation that the turn of `parts` starts from.
    base: Quaternion,
    parts: transition.Transition(Parts),
    /// Where the transform comes to rest, given back as it is once the
    /// transition is done, so that a finished transition leaves no trace of
    /// the trip through its parts.
    to: Mat4,

    /// What a transition moves: the parts of a decomposed matrix, with the
    /// rotation as a turn from the transition's `base`, which `Quaternion.exp`
    /// takes to a rotation.
    pub const Parts = struct {
        translation: Vec3,
        scale: Vec3,
        skew: Vec3,
        perspective: Vec4,
        turn: Vec3,
    };

    /// A transition from `from` to `to` that starts at rest at `start`, or
    /// null when either matrix cannot be decomposed. Before `start` it
    /// stays at `from`, so a later `start` is a delay.
    pub fn init(from: Mat4, to: Mat4, start: Timestamp, timing: Timing) ?Transition {
        const a = decompose(from) orelse return null;
        const b = decompose(to) orelse return null;
        return .{
            .base = a.quaternion,
            .parts = .init(partsOf(a, .zero), partsOf(b, a.quaternion.conjugate().times(b.quaternion).log()), start, timing),
            .to = to,
        };
    }

    /// The matrix at `now`.
    pub fn at(self: Transition, now: Timestamp) Mat4 {
        if (self.parts.isDone(now)) return self.to;
        const parts = self.parts.at(now);
        return recompose(.{
            .translation = parts.translation,
            .scale = parts.scale,
            .skew = parts.skew,
            .perspective = parts.perspective,
            .quaternion = self.base.times(.exp(parts.turn)),
        });
    }

    /// Whether the transform has arrived by `now`.
    pub fn isDone(self: Transition, now: Timestamp) bool {
        return self.parts.isDone(now);
    }

    /// The time at which the transform arrives.
    pub fn end(self: Transition) Timestamp {
        return self.parts.end();
    }

    /// A transition to `to` that takes over at `now`, from the matrix this
    /// one shows then and at the speed of each of its parts then, as
    /// `motion.Transition.retarget` does. The turn starts again from the
    /// rotation shown, so the way on is CSS's arc from there to `to`, and
    /// the speed of the turn is carried over to it. Null when `to` cannot be
    /// decomposed.
    pub fn retarget(self: Transition, to: Mat4, now: Timestamp, timing: Timing) ?Transition {
        const b = decompose(to) orelse return null;
        const parts = self.parts.at(now);
        var velocity = interpolate_values.fromVector(Parts, self.parts.velocityAt(now));
        const current = self.base.times(.exp(parts.turn));
        velocity.turn = carryTurn(parts.turn, velocity.turn);
        var from = parts;
        from.turn = .zero;
        return .{
            .base = current,
            .parts = .moving(from, interpolate_values.toVector(Parts, velocity), partsOf(b, current.conjugate().times(b.quaternion).log()), now, timing),
            .to = to,
        };
    }

    fn partsOf(d: Decomposed, turn: Vec3) Parts {
        return .{ .translation = d.translation, .scale = d.scale, .skew = d.skew, .perspective = d.perspective, .turn = turn };
    }
};

/// The rate of a turn about the rotation it has reached, given the turn
/// `turn` from a base and its rate `rate` there: the vector part of the
/// conjugate of `exp(turn)` times the derivative of `exp(turn)`. A turn
/// about one fixed axis keeps its rate.
fn carryTurn(turn: Vec3, rate: Vec3) Vec3 {
    const half = turn.mag();
    if (half < 1e-6) return rate;
    const axis = turn.scaled(1 / half);
    const along = axis.innerProd(rate);
    const swing = rate.minus(axis.scaled(along)).scaled(1 / half);
    const sine = @sin(half);
    return axis.scaled(along).plus(swing.scaled(sine * @cos(half))).minus(cross(axis, swing).scaled(sine * sine));
}

fn cross(a: Vec3, b: Vec3) Vec3 {
    return .{ .x = a.y * b.z - a.z * b.y, .y = a.z * b.x - a.x * b.z, .z = a.x * b.y - a.y * b.x };
}

fn determinant(a: [3][3]f32) f32 {
    return a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) -
        a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
        a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
}

/// The inverse of `a` times its determinant.
fn adjugate(a: [3][3]f32) [3][3]f32 {
    return .{
        .{ a[1][1] * a[2][2] - a[1][2] * a[2][1], a[0][2] * a[2][1] - a[0][1] * a[2][2], a[0][1] * a[1][2] - a[0][2] * a[1][1] },
        .{ a[1][2] * a[2][0] - a[1][0] * a[2][2], a[0][0] * a[2][2] - a[0][2] * a[2][0], a[0][2] * a[1][0] - a[0][0] * a[1][2] },
        .{ a[1][0] * a[2][1] - a[1][1] * a[2][0], a[0][1] * a[2][0] - a[0][0] * a[2][1], a[0][0] * a[1][1] - a[0][1] * a[1][0] },
    };
}

const testing = std.testing;
const pi = std.math.pi;

fn elementsOf(m: Mat4) [16]f32 {
    var all: [16]f32 = undefined;
    for ([4]Vec4{ m.r0, m.r1, m.r2, m.r3 }, 0..) |row, i| all[i * 4 ..][0..4].* = .{ row.x, row.y, row.z, row.w };
    return all;
}

fn expectMatrix(expected: Mat4, actual: Mat4, tolerance: f32) !void {
    for (elementsOf(expected), elementsOf(actual), 0..) |w, g, i| {
        if (@abs(w - g) > tolerance) {
            std.debug.print("element {d} of the matrix: expected {d}, found {d}\n", .{ i, w, g });
            return error.TestExpectedApproxEqAbs;
        }
    }
}

fn ms(milliseconds: i64) Timestamp {
    return .{ .nanoseconds = @as(i96, milliseconds) * std.time.ns_per_ms };
}

const linear_second: Timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .linear } };

test "a matrix decomposed and recomposed comes back as the same transform" {
    const matrices = [_]Mat4{
        .identity,
        .rotationX(0.5),
        .rotationY(-2.2),
        .rotationZ(3),
        Mat4.translation(.{ .x = 10, .y = -4, .z = 30 }).times(.rotationY(1.1)).times(.scaling(.{ .x = 2, .y = 0.5, .z = 3 })),
        // A mirror: the scale takes the sign.
        Mat4.rotationX(0.3).times(.scaling(.{ .x = -1, .y = 1, .z = 1 })),
        // A skew, and a perspective with a translation under it.
        Mat4.perspective(400).times(.translation(.{ .x = 5, .y = 6, .z = -7 })).times(.rotationX(0.7)).times(.{
            .r0 = .{ .x = 1, .y = 0.3, .z = 0, .w = 0 },
            .r1 = .{ .x = 0, .y = 1, .z = 0, .w = 0 },
            .r2 = .{ .x = 0, .y = 0, .z = 1, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        }),
    };
    for (matrices) |m| {
        // Divided by its corner element, as the pseudo code normalizes it,
        // which is the same transform.
        var normal = m;
        for ([_]*Vec4{ &normal.r0, &normal.r1, &normal.r2, &normal.r3 }) |row| row.* = .{ .x = row.x / m.r3.w, .y = row.y / m.r3.w, .z = row.z / m.r3.w, .w = row.w / m.r3.w };
        try expectMatrix(normal, recompose(decompose(m).?), 1e-5);
    }
}

test "a rotation decomposes to the quaternion of its axis and half its angle" {
    const parts = decompose(.rotationX(0.5)).?;
    try testing.expectApproxEqAbs(@sin(@as(f32, 0.25)), parts.quaternion.x, 1e-6);
    try testing.expectApproxEqAbs(@cos(@as(f32, 0.25)), parts.quaternion.w, 1e-6);
    const turned = decompose(.rotationY(1)).?;
    try testing.expectApproxEqAbs(@sin(@as(f32, 0.5)), turned.quaternion.y, 1e-6);
}

test "a matrix with no inverse cannot be decomposed" {
    try testing.expectEqual(null, decompose(.scaling(.{ .x = 0, .y = 1, .z = 1 })));
    var flat: Mat4 = .identity;
    flat.r3.w = 0;
    try testing.expectEqual(null, decompose(flat));
}

test "CSS's interpolation turns a rotation along its arc and moves the other parts on straight lines" {
    // From rotateY(0) to rotateY(90deg), half way is rotateY(45deg).
    const a = decompose(.identity).?;
    const b = decompose(.rotationY(pi / 2.0)).?;
    try expectMatrix(.rotationY(pi / 4.0), recompose(interpolate(a, b, 0.5)), 1e-6);
    // A translation and a scale move on straight lines.
    const c = decompose(Mat4.translation(.{ .x = 10, .y = 0, .z = 0 }).times(.scaling(.{ .x = 1, .y = 1, .z = 1 }))).?;
    const d = decompose(Mat4.translation(.{ .x = 110, .y = -20, .z = 0 }).times(.scaling(.{ .x = 2, .y = 3, .z = 1 }))).?;
    try expectMatrix(Mat4.translation(.{ .x = 35, .y = -5, .z = 0 }).times(.scaling(.{ .x = 1.25, .y = 1.5, .z = 1 })), recompose(interpolate(c, d, 0.25)), 1e-5);
    // Two axes: half way between a quarter turn about x and one about y is
    // the turn about the axis between them by the angle their arc halves.
    const x = decompose(.rotationX(pi / 2.0)).?.quaternion;
    const y = decompose(.rotationY(pi / 2.0)).?.quaternion;
    const half = x.slerp(y, 0.5);
    const sum: Quaternion = .{ .x = x.x + y.x, .y = x.y + y.y, .z = x.z + y.z, .w = x.w + y.w };
    const norm = @sqrt(sum.innerProd(sum));
    try testing.expectApproxEqAbs(sum.x / norm, half.x, 1e-6);
    try testing.expectApproxEqAbs(sum.y / norm, half.y, 1e-6);
    try testing.expectApproxEqAbs(sum.w / norm, half.w, 1e-6);
}

test "a full turn decomposes to no turn at all" {
    // `Box.transform` holds a matrix, and the matrix of 360 degrees is the
    // identity's, so a transition between them shows no motion.
    const a = decompose(.identity).?;
    const b = decompose(.rotationY(2 * pi)).?;
    for ([_]f32{ 0.25, 0.5, 0.75 }) |t| try expectMatrix(.identity, recompose(interpolate(a, b, t)), 1e-6);
}

test "a transition samples the matrices of CSS's interpolation at each eased fraction" {
    const from = Mat4.translation(.{ .x = 20, .y = 0, .z = 0 }).times(.rotationX(0.2));
    const to = Mat4.translation(.{ .x = -40, .y = 15, .z = 8 }).times(.rotationY(2.5)).times(.rotationX(-0.4)).times(.scaling(.{ .x = 1.5, .y = 1, .z = 0.5 }));
    const a = decompose(from).?;
    const b = decompose(to).?;
    for ([_]Timing{ linear_second, .{ .eased = .{ .duration = .fromSeconds(1), .easing = .ease_in_out } } }) |timing| {
        const moving = Transition.init(from, to, ms(500), timing).?;
        for ([_]i64{ 500, 600, 750, 1000, 1250, 1400 }) |at| {
            const fraction = @as(f32, @floatFromInt(at - 500)) / 1000;
            const eased = timing.eased.easing.at(fraction);
            try expectMatrix(recompose(interpolate(a, b, eased)), moving.at(ms(at)), 2e-5);
        }
        // Before the start it waits at the first matrix, and at the end it
        // gives back the second one as it was.
        try expectMatrix(from, moving.at(ms(0)), 1e-5);
        try testing.expectEqual(to, moving.at(ms(1500)));
        try testing.expect(moving.isDone(ms(1500)));
        try testing.expect(!moving.isDone(ms(1499)));
    }
}

test "the way between two matrices is CSS's interpolation at each fraction, and gives its ends as they were" {
    const from = Mat4.translation(.{ .x = 20, .y = 0, .z = 0 }).times(.rotationX(0.2));
    const to = Mat4.translation(.{ .x = -40, .y = 15, .z = 8 }).times(.rotationY(2.5)).times(.scaling(.{ .x = 1.5, .y = 1, .z = 0.5 }));
    const way = Between.init(from, to).?;
    for ([_]f32{ -0.1, 0.25, 0.5, 0.9, 1.2 }) |fraction| {
        try expectMatrix(recompose(interpolate(decompose(from).?, decompose(to).?, fraction)), way.at(fraction), 1e-6);
    }
    try testing.expectEqual(from, way.at(0));
    try testing.expectEqual(to, way.at(1));
    try testing.expectEqual(null, Between.init(.identity, .scaling(.{ .x = 0, .y = 1, .z = 1 })));
}

test "a card that flips turns half way round about its vertical axis" {
    const flip = Transition.init(.identity, .rotationY(pi), ms(0), linear_second).?;
    // Half way it stands edge on, and at a quarter it has turned 45 degrees,
    // one way or the other as the rounding of sin(pi) picks.
    const middle = flip.at(ms(500));
    try testing.expectApproxEqAbs(@as(f32, 0), middle.r0.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1), @abs(middle.r0.z), 1e-6);
    const quarter = flip.at(ms(250));
    try testing.expectApproxEqAbs(@cos(@as(f32, pi / 4.0)), quarter.r0.x, 1e-6);
    try testing.expectApproxEqAbs(@as(f32, 1), quarter.r1.y, 1e-6);
}

/// How fast each element of the matrix changes over `h` microseconds
/// after `at`, for each microsecond, when `h` is above zero, and before it
/// when it is below.
fn rateOf(moving: Transition, at: i64, h: i64) [16]f32 {
    const now = elementsOf(moving.at(us(at)));
    const other = elementsOf(moving.at(us(at + h)));
    var rate: [16]f32 = undefined;
    for (&rate, now, other) |*r, a, b| r.* = (b - a) / @as(f32, @floatFromInt(h));
    return rate;
}

fn us(microseconds: i64) Timestamp {
    return .{ .nanoseconds = @as(i96, microseconds) * std.time.ns_per_us };
}

test "a retarget keeps the matrix and the speed of each of its elements" {
    const timing: Timing = .{ .eased = .{ .duration = .fromSeconds(1), .easing = .ease } };
    const first = Transition.init(.identity, .rotationY(pi), ms(0), timing).?;
    const spring: Timing = .{ .spring = .{ .stiffness = 120, .damping = 18 } };
    // Turned back the way it came, and turned onto another axis.
    const retargets = [_]struct { to: Mat4, moment: i64, timing: Timing }{
        .{ .to = .identity, .moment = 400_000, .timing = timing },
        .{ .to = .rotationX(1), .moment = 300_000, .timing = spring },
    };
    for (retargets) |retarget| {
        const next = first.retarget(retarget.to, us(retarget.moment), retarget.timing).?;
        try expectMatrix(first.at(us(retarget.moment)), next.at(us(retarget.moment)), 1e-6);
        // Measured over a tenth of a millisecond on each side.
        const before = rateOf(first, retarget.moment, -100);
        const after = rateOf(next, retarget.moment, 100);
        var fastest: f32 = 0;
        for (before) |rate| fastest = @max(fastest, @abs(rate));
        try testing.expect(fastest > 1e-6);
        for (before, after) |b, a| try testing.expectApproxEqAbs(b, a, fastest * 0.05);
        try testing.expectEqual(retarget.to, next.at(next.end()));
    }
}

test "a turn carried about the rotation it reached keeps its speed" {
    // The rate of a turn, measured on the rotation it reaches, is the same
    // whether the turn is counted from the identity or from where it is.
    const turn: Vec3 = .{ .x = 0.3, .y = -0.2, .z = 0.5 };
    const rate: Vec3 = .{ .x = -0.7, .y = 0.4, .z = 0.1 };
    const h: f32 = 1e-3;
    const now = Quaternion.exp(turn);
    const later = Quaternion.exp(turn.plus(rate.scaled(h)));
    const step = now.conjugate().times(later).log().scaled(1 / h);
    const carried = carryTurn(turn, rate);
    try testing.expectApproxEqAbs(step.x, carried.x, 1e-2);
    try testing.expectApproxEqAbs(step.y, carried.y, 1e-2);
    try testing.expectApproxEqAbs(step.z, carried.z, 1e-2);
}
