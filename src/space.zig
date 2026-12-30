//! CSS's shared 3D space: the vectors and 4x4 matrices of 3D transforms, the
//! map between a plane and the screen, and the back-to-front order of a 3D
//! rendering context's planes, split where they cross. A `Mat4` applies to a
//! column vector, as css-transforms-2's do, so `a.times(b)` applies `b` first.
//! `Vec3`, `Vec4` and `Mat4` come from the `geom` package at `51d6102`.

const std = @import("std");
const geometry = @import("geometry.zig");

pub const Bsp = @import("space/Bsp.zig");
pub const Order = @import("space/Order.zig");
pub const Overlap = @import("space/Overlap.zig");

pub const Vec3 = extern struct {
    x: f32,
    y: f32,
    z: f32,

    pub const zero: Vec3 = .{ .x = 0, .y = 0, .z = 0 };

    pub fn plus(self: Vec3, other: Vec3) Vec3 {
        return .{ .x = self.x + other.x, .y = self.y + other.y, .z = self.z + other.z };
    }

    pub fn minus(self: Vec3, other: Vec3) Vec3 {
        return .{ .x = self.x - other.x, .y = self.y - other.y, .z = self.z - other.z };
    }

    pub fn scaled(self: Vec3, factor: f32) Vec3 {
        return .{ .x = self.x * factor, .y = self.y * factor, .z = self.z * factor };
    }

    pub fn innerProd(self: Vec3, other: Vec3) f32 {
        return @mulAdd(f32, self.x, other.x, @mulAdd(f32, self.y, other.y, self.z * other.z));
    }

    pub fn mag(self: Vec3) f32 {
        return @sqrt(self.innerProd(self));
    }

    /// `.zero` stays `.zero`.
    pub fn normalized(self: Vec3) Vec3 {
        const mag_sq = self.innerProd(self);
        if (mag_sq == 0) return self;
        return self.scaled(1.0 / @sqrt(mag_sq));
    }
};

pub const Vec4 = extern struct {
    x: f32,
    y: f32,
    z: f32,
    w: f32,

    pub fn innerProd(self: Vec4, other: Vec4) f32 {
        return @mulAdd(f32, self.x, other.x, self.y * other.y) + @mulAdd(f32, self.z, other.z, self.w * other.w);
    }

    /// The point this homogeneous vector stands for, divided through by `w`.
    pub fn toCartesian(self: Vec4) Vec3 {
        return .{ .x = self.x / self.w, .y = self.y / self.w, .z = self.z / self.w };
    }
};

pub const Mat4 = extern struct {
    r0: Vec4,
    r1: Vec4,
    r2: Vec4,
    r3: Vec4,

    pub const identity: Mat4 = .{
        .r0 = .{ .x = 1, .y = 0, .z = 0, .w = 0 },
        .r1 = .{ .x = 0, .y = 1, .z = 0, .w = 0 },
        .r2 = .{ .x = 0, .y = 0, .z = 1, .w = 0 },
        .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
    };

    /// `lhs` applied after `rhs`.
    pub fn times(lhs: Mat4, rhs: Mat4) Mat4 {
        const V4 = @Vector(4, f32);
        const b: V4 = .{ rhs.r0.x, rhs.r0.y, rhs.r0.z, rhs.r0.w };
        const d: V4 = .{ rhs.r1.x, rhs.r1.y, rhs.r1.z, rhs.r1.w };
        const f: V4 = .{ rhs.r2.x, rhs.r2.y, rhs.r2.z, rhs.r2.w };
        const h: V4 = .{ rhs.r3.x, rhs.r3.y, rhs.r3.z, rhs.r3.w };
        var rows: [4]V4 = undefined;
        for (&rows, [4]Vec4{ lhs.r0, lhs.r1, lhs.r2, lhs.r3 }) |*row, l| {
            const temp2 = @mulAdd(V4, @splat(l.z), f, @as(V4, @splat(l.w)) * h);
            const temp = @mulAdd(V4, @splat(l.y), d, temp2);
            row.* = @mulAdd(V4, @splat(l.x), b, temp);
        }
        return .{
            .r0 = .{ .x = rows[0][0], .y = rows[0][1], .z = rows[0][2], .w = rows[0][3] },
            .r1 = .{ .x = rows[1][0], .y = rows[1][1], .z = rows[1][2], .w = rows[1][3] },
            .r2 = .{ .x = rows[2][0], .y = rows[2][1], .z = rows[2][2], .w = rows[2][3] },
            .r3 = .{ .x = rows[3][0], .y = rows[3][1], .z = rows[3][2], .w = rows[3][3] },
        };
    }

    /// The matrix with a scale by `factor` along every axis after it, which
    /// is `scaling` times it for less than a product.
    pub fn scaled(self: Mat4, factor: f32) Mat4 {
        var result = self;
        inline for (.{ "r0", "r1", "r2" }) |name| {
            const row = @field(self, name);
            @field(result, name) = .{ .x = row.x * factor, .y = row.y * factor, .z = row.z * factor, .w = row.w * factor };
        }
        return result;
    }

    pub fn timesVec4(self: Mat4, v: Vec4) Vec4 {
        return .{
            .x = self.r0.innerProd(v),
            .y = self.r1.innerProd(v),
            .z = self.r2.innerProd(v),
            .w = self.r3.innerProd(v),
        };
    }

    /// The matrix with its row for z set to zero, which lays whatever it
    /// places flat on the plane z = 0, as CSS flattens a 3D transformed
    /// element into the plane of a parent whose `transform-style` is `flat`.
    pub fn flattened(self: Mat4) Mat4 {
        var flat = self;
        flat.r2 = .{ .x = 0, .y = 0, .z = 0, .w = 0 };
        return flat;
    }

    /// Whether a plane that this accumulated 3D matrix places shows its back to
    /// the viewer. css-transforms-2 reads row 3, column 3 of the matrix, which is
    /// right only for a viewer infinitely far away. This takes the plane's normal
    /// through the inverse transpose, perspective and all, and compares the signs
    /// of the cofactor there and the determinant, as Chromium does. A matrix with
    /// no inverse shows no back. A translation or a positive scale applied after
    /// the matrix keeps the answer.
    pub fn showsBack(self: Mat4) bool {
        const det = self.determinant();
        if (det == 0) return false;
        // The minor of row 3, column 3: rows 1, 2 and 4, columns 1, 2 and 4.
        const cofactor = det3(
            .{ self.r0.x, self.r0.y, self.r0.w },
            .{ self.r1.x, self.r1.y, self.r1.w },
            .{ self.r3.x, self.r3.y, self.r3.w },
        );
        return (cofactor < 0) != (det < 0);
    }

    /// The determinant, by the 2 by 2 minors of the first two rows and of
    /// the last two.
    pub fn determinant(self: Mat4) f32 {
        const a = self.r0;
        const b = self.r1;
        const c = self.r2;
        const d = self.r3;
        const s0 = a.x * b.y - b.x * a.y;
        const s1 = a.x * b.z - b.x * a.z;
        const s2 = a.x * b.w - b.x * a.w;
        const s3 = a.y * b.z - b.y * a.z;
        const s4 = a.y * b.w - b.y * a.w;
        const s5 = a.z * b.w - b.z * a.w;
        const c5 = c.z * d.w - d.z * c.w;
        const c4 = c.y * d.w - d.y * c.w;
        const c3 = c.y * d.z - d.y * c.z;
        const c2 = c.x * d.w - d.x * c.w;
        const c1 = c.x * d.z - d.x * c.z;
        const c0 = c.x * d.y - d.x * c.y;
        return s0 * c5 - s1 * c4 + s2 * c3 + s3 * c2 - s4 * c1 + s5 * c0;
    }

    /// Whether the matrix leaves every point of the plane z = 0 where it is,
    /// seen from the same side, as a perspective around no move does.
    pub fn keepsPlane(self: Mat4) bool {
        const V12 = @Vector(12, f32);
        const kept: V12 = .{ self.r0.x, self.r0.y, self.r0.w, self.r1.x, self.r1.y, self.r1.w, self.r2.x, self.r2.y, self.r2.w, self.r3.x, self.r3.y, self.r3.w };
        return @reduce(.And, kept == V12{ 1, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 1 }) and self.r2.z > 0;
    }

    /// Whether the matrix moves each point within the plane of its z, as every
    /// 2D transform does.
    pub fn isPlanar(self: Mat4) bool {
        const V8 = @Vector(8, f32);
        const depth: V8 = .{ self.r2.x, self.r2.y, self.r2.z, self.r2.w, self.r3.x, self.r3.y, self.r3.z, self.r3.w };
        return @reduce(.And, depth == V8{ 0, 0, 1, 0, 0, 0, 0, 1 });
    }

    /// Whether the matrix lays space onto a plane, a line or a point, so that
    /// it has no inverse.
    pub fn isSingular(self: Mat4) bool {
        // Most matrices move a plane within itself.
        if (self.isPlanar()) return self.r0.x * self.r1.y == self.r1.x * self.r0.y;
        return self.determinant() == 0;
    }

    fn det3(r0: [3]f32, r1: [3]f32, r2: [3]f32) f32 {
        return r0[0] * (r1[1] * r2[2] - r1[2] * r2[1]) -
            r0[1] * (r1[0] * r2[2] - r1[2] * r2[0]) +
            r0[2] * (r1[0] * r2[1] - r1[1] * r2[0]);
    }

    /// CSS's `translate3d(x, y, z)`.
    pub fn translation(delta: Vec3) Mat4 {
        return .{
            .r0 = .{ .x = 1, .y = 0, .z = 0, .w = delta.x },
            .r1 = .{ .x = 0, .y = 1, .z = 0, .w = delta.y },
            .r2 = .{ .x = 0, .y = 0, .z = 1, .w = delta.z },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
    }

    /// CSS's `scale3d(x, y, z)`.
    pub fn scaling(factors: Vec3) Mat4 {
        return .{
            .r0 = .{ .x = factors.x, .y = 0, .z = 0, .w = 0 },
            .r1 = .{ .x = 0, .y = factors.y, .z = 0, .w = 0 },
            .r2 = .{ .x = 0, .y = 0, .z = factors.z, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
    }

    /// CSS's `rotate3d(x, y, z, angle)`, with the angle in radians, by the
    /// matrix of css-transforms-2 §Rotate3dDefined. A turn about one of the
    /// axes is the same as `rotationX`, `rotationY` or `rotationZ` gives, and
    /// an `axis` of no length turns nothing.
    pub fn rotation(axis: Vec3, angle: f32) Mat4 {
        const length = axis.mag();
        if (length == 0) return .identity;
        if (axis.y == 0 and axis.z == 0) return rotationX(if (axis.x < 0) -angle else angle);
        if (axis.x == 0 and axis.z == 0) return rotationY(if (axis.y < 0) -angle else angle);
        if (axis.x == 0 and axis.y == 0) return rotationZ(if (axis.z < 0) -angle else angle);
        const x = axis.x / length;
        const y = axis.y / length;
        const z = axis.z / length;
        const s, const c = sinCos(angle);
        const rest = 1 - c;
        return .{
            .r0 = .{ .x = 1 - (y * y + z * z) * rest, .y = x * y * rest - z * s, .z = x * z * rest + y * s, .w = 0 },
            .r1 = .{ .x = x * y * rest + z * s, .y = 1 - (x * x + z * z) * rest, .z = y * z * rest - x * s, .w = 0 },
            .r2 = .{ .x = x * z * rest - y * s, .y = y * z * rest + x * s, .z = 1 - (x * x + y * y) * rest, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
    }

    /// CSS's `rotateX(angle)`, with the angle in radians.
    pub fn rotationX(angle: f32) Mat4 {
        const s, const c = sinCos(angle);
        return .{
            .r0 = .{ .x = 1, .y = 0, .z = 0, .w = 0 },
            .r1 = .{ .x = 0, .y = c, .z = -s, .w = 0 },
            .r2 = .{ .x = 0, .y = s, .z = c, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
    }

    /// CSS's `rotateY(angle)`, with the angle in radians.
    pub fn rotationY(angle: f32) Mat4 {
        const s, const c = sinCos(angle);
        return .{
            .r0 = .{ .x = c, .y = 0, .z = s, .w = 0 },
            .r1 = .{ .x = 0, .y = 1, .z = 0, .w = 0 },
            .r2 = .{ .x = -s, .y = 0, .z = c, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
    }

    /// CSS's `rotateZ(angle)` and `rotate(angle)`, with the angle in
    /// radians. A positive angle turns clockwise on screen, since y grows
    /// downward.
    pub fn rotationZ(angle: f32) Mat4 {
        const s, const c = sinCos(angle);
        return .{
            .r0 = .{ .x = c, .y = -s, .z = 0, .w = 0 },
            .r1 = .{ .x = s, .y = c, .z = 0, .w = 0 },
            .r2 = .{ .x = 0, .y = 0, .z = 1, .w = 0 },
            .r3 = .{ .x = 0, .y = 0, .z = 0, .w = 1 },
        };
    }

    /// CSS's `perspective(distance)`: the viewer stands `distance` in front
    /// of the plane z = 0, and a point nearer to it draws larger.
    pub fn perspective(distance: f32) Mat4 {
        var m = identity;
        m.r3.z = -1 / distance;
        return m;
    }

    /// The matrix as it applies about `origin`, as CSS applies a transform
    /// about its `transform-origin` and a perspective about its
    /// `perspective-origin`: moved so that `origin` is where it turns.
    pub fn about(self: Mat4, origin: Vec3) Mat4 {
        // The product of the three, less what a translation leaves as it is.
        const V4 = @Vector(4, f32);
        const last: V4 = .{ self.r3.x, self.r3.y, self.r3.z, self.r3.w };
        var result: Mat4 = undefined;
        inline for (.{ "r0", "r1", "r2", "r3" }, .{ origin.x, origin.y, origin.z, 0 }) |name, by| {
            const own = @field(self, name);
            const row = @as(V4, .{ own.x, own.y, own.z, own.w }) + @as(V4, @splat(by)) * last;
            const w = @mulAdd(f32, row[0], -origin.x, @mulAdd(f32, row[1], -origin.y, @mulAdd(f32, row[2], -origin.z, row[3])));
            @field(result, name) = .{ .x = row[0], .y = row[1], .z = row[2], .w = w };
        }
        return result;
    }
};

/// The sine and the cosine of `angle` radians, exact for an angle that is as
/// near to a whole number of right angles as an `f32` gets, so that a full
/// turn moves nothing.
fn sinCos(angle: f32) [2]f32 {
    const quarters = @round(angle * (2.0 / std.math.pi));
    if (@abs(angle - quarters * (std.math.pi / 2.0)) <= @abs(angle) * (2 * std.math.floatEps(f32))) {
        const quarter = @mod(quarters, 4);
        if (quarter == 0) return .{ 0, 1 };
        if (quarter == 1) return .{ 1, 0 };
        if (quarter == 2) return .{ 0, -1 };
        return .{ -1, 0 };
    }
    return .{ @sin(angle), @cos(angle) };
}

/// A line in a plane's own coordinates, and the side of it to keep: the
/// points where `a * x + b * y + c` is not negative.
pub const HalfPlane = extern struct {
    a: f32,
    b: f32,
    c: f32,

    pub fn holds(half: HalfPlane, x: f32, y: f32) bool {
        return @mulAdd(f32, half.a, x, @mulAdd(f32, half.b, y, half.c)) >= 0;
    }

    /// The same half-plane in the coordinates of another plane that lies in
    /// this one, whose points `map` takes into this plane's coordinates. A
    /// point keeps its side as long as `map` gives it a positive third
    /// coordinate, which is true of a point in front of the viewer.
    pub fn through(half: HalfPlane, map: Homography) HalfPlane {
        const h = map.h;
        return .{
            .a = half.a * h[0][0] + half.b * h[1][0] + half.c * h[2][0],
            .b = half.a * h[0][1] + half.b * h[1][1] + half.c * h[2][1],
            .c = half.a * h[0][2] + half.b * h[1][2] + half.c * h[2][2],
        };
    }

    /// The four half-planes whose common part is `rect`.
    pub fn around(rect: geometry.Rect) [4]HalfPlane {
        return .{
            .{ .a = 1, .b = 0, .c = -rect.x },
            .{ .a = -1, .b = 0, .c = rect.x + rect.w },
            .{ .a = 0, .b = 1, .c = -rect.y },
            .{ .a = 0, .b = -1, .c = rect.y + rect.h },
        };
    }
};

/// The map between a plane's own coordinates and the screen, or another
/// plane. A point `(x, y)` of the plane lands at `h * (x, y, 1)`, divided
/// by its third coordinate. It is the rows of a 4x4 matrix for x, y and w,
/// and its columns for x, y and the translation, since the plane has z = 0.
pub const Homography = struct {
    h: [3][3]f32,

    /// The part of `m` that places the points of the plane z = 0.
    pub fn of(m: Mat4) Homography {
        return .{ .h = .{
            .{ m.r0.x, m.r0.y, m.r0.w },
            .{ m.r1.x, m.r1.y, m.r1.w },
            .{ m.r3.x, m.r3.y, m.r3.w },
        } };
    }

    /// The map that undoes this one. A map that flattens the plane to a line
    /// has none, and gives a map of infinities.
    pub fn inverse(map: Homography) Homography {
        const m = map.h;
        const c00 = m[1][1] * m[2][2] - m[1][2] * m[2][1];
        const c01 = m[1][2] * m[2][0] - m[1][0] * m[2][2];
        const c02 = m[1][0] * m[2][1] - m[1][1] * m[2][0];
        const det = m[0][0] * c00 + m[0][1] * c01 + m[0][2] * c02;
        const f = 1 / det;
        return .{ .h = .{
            .{ c00 * f, (m[0][2] * m[2][1] - m[0][1] * m[2][2]) * f, (m[0][1] * m[1][2] - m[0][2] * m[1][1]) * f },
            .{ c01 * f, (m[0][0] * m[2][2] - m[0][2] * m[2][0]) * f, (m[0][2] * m[1][0] - m[0][0] * m[1][2]) * f },
            .{ c02 * f, (m[0][1] * m[2][0] - m[0][0] * m[2][1]) * f, (m[0][0] * m[1][1] - m[0][1] * m[1][0]) * f },
        } };
    }

    /// The map that does what `rhs` does and then what `lhs` does.
    pub fn times(lhs: Homography, rhs: Homography) Homography {
        var product: Homography = undefined;
        for (&product.h, lhs.h) |*row, l| {
            for (row, 0..) |*entry, column| entry.* = l[0] * rhs.h[0][column] + l[1] * rhs.h[1][column] + l[2] * rhs.h[2][column];
        }
        return product;
    }

    /// Where a point lands, as three coordinates whose third divides the
    /// first two.
    pub fn apply(map: Homography, x: f32, y: f32) [3]f32 {
        const h = map.h;
        return .{
            h[0][0] * x + h[0][1] * y + h[0][2],
            h[1][0] * x + h[1][1] * y + h[1][2],
            h[2][0] * x + h[2][1] * y + h[2][2],
        };
    }
};

test "a scale after a matrix is the product with that scale" {
    const m = Mat4.perspective(600).times(Mat4.rotation(.{ .x = 1, .y = 2, .z = 3 }, 0.7).about(.{ .x = 30, .y = 40, .z = 0 }));
    try std.testing.expectEqual(Mat4.scaling(.{ .x = 1.5, .y = 1.5, .z = 1.5 }).times(m), m.scaled(1.5));
}

test "a perspective draws a point in front of the plane larger and keeps it in front" {
    const m = Mat4.translation(.{ .x = 640, .y = 400, .z = 0 }).times(Mat4.perspective(1000));
    const near = m.timesVec4(.{ .x = 100, .y = 0, .z = 500, .w = 1 }).toCartesian();
    const far = m.timesVec4(.{ .x = 100, .y = 0, .z = -500, .w = 1 }).toCartesian();
    try std.testing.expectApproxEqAbs(@as(f32, 840), near.x, 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, 640 + 100.0 / 1.5), far.x, 1e-3);
    try std.testing.expect(near.z > far.z);
}

test "a turn by right angles is exact, and one about an axis is that axis's own" {
    const right = std.math.pi / 2.0;
    try std.testing.expectEqual(Mat4.identity, Mat4.rotationZ(4 * right));
    try std.testing.expectEqual(Mat4.scaling(.{ .x = -1, .y = -1, .z = 1 }), Mat4.rotationZ(-2 * right));
    try std.testing.expectEqual(Mat4.rotationX(-right), Mat4.rotationX(3 * right));
    try std.testing.expectEqual(@as(f32, 1), Mat4.rotationZ(5 * right).r1.x);
    try std.testing.expectEqual(@sin(@as(f32, 1e-6)), Mat4.rotationZ(1e-6).r1.x);
    for ([_]f32{ 0.3, right, 2.5 }) |angle| {
        try std.testing.expectEqual(Mat4.rotationX(angle), Mat4.rotation(.{ .x = 2, .y = 0, .z = 0 }, angle));
        try std.testing.expectEqual(Mat4.rotationY(-angle), Mat4.rotation(.{ .x = 0, .y = -1, .z = 0 }, angle));
        try std.testing.expectEqual(Mat4.rotationZ(angle), Mat4.rotation(.{ .x = 0, .y = 0, .z = 1 }, angle));
    }
    // A third of a turn about the diagonal takes x to y, y to z and z to x.
    const m = Mat4.rotation(.{ .x = 1, .y = 1, .z = 1 }, 2 * std.math.pi / 3.0);
    try std.testing.expectApproxEqAbs(@as(f32, 1), m.r1.x, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), m.r2.y, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 1), m.r0.z, 1e-6);
}

test "a matrix about a point is the product of it with a translation on each side" {
    const origin: Vec3 = .{ .x = 31.7, .y = -12.3, .z = 5.1 };
    const turned = Mat4.rotation(.{ .x = 1, .y = 2, .z = 3 }, 0.7);
    for ([_]Mat4{ .identity, .translation(.{ .x = 0.3, .y = 7, .z = -2 }), turned, Mat4.perspective(180).times(turned) }) |matrix| {
        const product = Mat4.translation(origin).times(matrix).times(.translation(origin.scaled(-1)));
        try std.testing.expectEqual(product, matrix.about(origin));
    }
}

test "a matrix that lays space onto a plane is singular, and an edge-on turn is not" {
    try std.testing.expect(!Mat4.identity.isSingular());
    try std.testing.expect(!Mat4.rotation(.{ .x = 0, .y = 1, .z = 0 }, std.math.pi / 2.0).isSingular());
    try std.testing.expect(Mat4.scaling(.{ .x = 0, .y = 1, .z = 1 }).isSingular());
    try std.testing.expect(Mat4.scaling(.{ .x = 1, .y = 1, .z = 0 }).isSingular());
    const sheared: Mat4 = .{ .r0 = .{ .x = 1, .y = 2, .z = 0, .w = 5 }, .r1 = .{ .x = 2, .y = 4, .z = 0, .w = 0 }, .r2 = Mat4.identity.r2, .r3 = Mat4.identity.r3 };
    try std.testing.expect(sheared.isSingular());
}

test "a perspective keeps the plane as it is, and what moves it, lays it flat or turns it over does not" {
    try std.testing.expect(Mat4.identity.keepsPlane());
    try std.testing.expect(Mat4.perspective(180).keepsPlane());
    try std.testing.expect(Mat4.scaling(.{ .x = 1, .y = 1, .z = 2 }).keepsPlane());
    try std.testing.expect(!Mat4.translation(.{ .x = 0, .y = 0, .z = 1 }).keepsPlane());
    try std.testing.expect(!Mat4.scaling(.{ .x = 1, .y = 1, .z = 0 }).keepsPlane());
    // Moves nothing and shows the back.
    try std.testing.expect(!Mat4.scaling(.{ .x = 1, .y = 1, .z = -1 }).keepsPlane());
}

test "a quarter turn about y takes x to minus z" {
    const p = Mat4.rotationY(std.math.pi / 2.0).timesVec4(.{ .x = 1, .y = 0, .z = 0, .w = 1 });
    try std.testing.expectApproxEqAbs(@as(f32, -1), p.z, 1e-6);
    try std.testing.expectApproxEqAbs(@as(f32, 0), p.x, 1e-6);
}

test "a turn about a point keeps that point where it is" {
    const m = Mat4.rotationZ(1.1).about(.{ .x = 30, .y = 40, .z = 0 });
    const kept = m.timesVec4(.{ .x = 30, .y = 40, .z = 0, .w = 1 });
    try std.testing.expectApproxEqAbs(@as(f32, 30), kept.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 40), kept.y, 1e-4);
    const moved = m.timesVec4(.{ .x = 40, .y = 40, .z = 0, .w = 1 });
    try std.testing.expectApproxEqAbs(@as(f32, 30 + 10 * @cos(1.1)), moved.x, 1e-4);
    try std.testing.expectApproxEqAbs(@as(f32, 40 + 10 * @sin(1.1)), moved.y, 1e-4);
}

test "a homography and its inverse undo each other" {
    const m = Mat4.translation(.{ .x = 200, .y = 150, .z = 0 }).times(Mat4.perspective(600)).times(Mat4.rotationY(0.6)).times(Mat4.rotationX(-0.3));
    const map: Homography = .of(m);
    const back = map.inverse();
    const on_screen = map.apply(12, -7);
    const again = back.apply(on_screen[0] / on_screen[2], on_screen[1] / on_screen[2]);
    try std.testing.expectApproxEqAbs(@as(f32, 12), again[0] / again[2], 1e-3);
    try std.testing.expectApproxEqAbs(@as(f32, -7), again[1] / again[2], 1e-3);
}

test "a plane shows its back past a quarter turn, whatever the perspective it is seen through" {
    try std.testing.expect(!Mat4.identity.showsBack());
    try std.testing.expect(!Mat4.rotationY(1.5).showsBack());
    try std.testing.expect(Mat4.rotationY(1.65).showsBack());
    try std.testing.expect(Mat4.rotationX(-3).showsBack());
    const seen = Mat4.scaling(.{ .x = 2, .y = 2, .z = 2 }).times(Mat4.perspective(300).about(.{ .x = 50, .y = 40, .z = 0 }));
    try std.testing.expect(seen.times(Mat4.rotationY(2).about(.{ .x = 80, .y = 0, .z = 0 })).showsBack());
    try std.testing.expect(!seen.times(Mat4.rotationY(1).about(.{ .x = 80, .y = 0, .z = 0 })).showsBack());
}

test "a plane that faces away from where a perspective puts the viewer shows its back, though it turns less than a quarter" {
    // The viewer stands 100 in front of the origin.
    const seen = Mat4.perspective(100);
    try std.testing.expect(seen.times(Mat4.rotationY(0.5).about(.{ .x = 500, .y = 0, .z = 0 })).showsBack());
    try std.testing.expect(!seen.times(Mat4.rotationY(-0.5).about(.{ .x = 500, .y = 0, .z = 0 })).showsBack());
    try std.testing.expect(!seen.times(Mat4.rotationY(0.5).about(.{ .x = -500, .y = 0, .z = 0 })).showsBack());
    try std.testing.expect(!Mat4.scaling(.{ .x = 0, .y = 1, .z = 1 }).showsBack());
}

test "a half-plane keeps its points through a map into its plane" {
    // The half x >= 10 of a plane, seen from a plane moved by (4, 0).
    const half: HalfPlane = .{ .a = 1, .b = 0, .c = -10 };
    const moved = half.through(.of(Mat4.translation(.{ .x = 4, .y = 0, .z = 0 })));
    try std.testing.expect(moved.holds(6, 0));
    try std.testing.expect(!moved.holds(5.9, 3));
    const sides = HalfPlane.around(.{ .x = 1, .y = 2, .w = 3, .h = 4 });
    for (sides) |side| try std.testing.expect(side.holds(2.5, 4));
    try std.testing.expect(!sides[1].holds(4.5, 4));
}

test {
    _ = Bsp;
    _ = Order;
    _ = Overlap;
    _ = @import("space/test.zig");
}
