//! What the software renderer does to the texture of an effect group: the
//! filter functions of filter-effects-1 §filter-functions, the shapes of a
//! clip path of css-masking-1 §the-clip-path, and the separable blend modes
//! of compositing-1 §blending. `Renderer.zig` draws a group's records into
//! a `Layer` and hands it here.
//!
//! A layer holds premultiplied colors from 0 to 1, one `Color` a pixel, so
//! that a chain of filters loses nothing between its steps. A blur is a
//! Gaussian, sampled over three standard deviations on each side and
//! applied across and then down, as a separable filter is. The color
//! filters work on colors with straight alpha in sRGB, as browsers apply
//! CSS's filter functions.
//!
//! The functions take their buffers from the caller, as `std.sort` and
//! `std.mem` functions take slices, so that a renderer keeps their room
//! between frames.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const Picture = @import("../scene.zig").Picture;
const style = @import("../style.zig");

/// A premultiplied color: red, green and blue times alpha, and alpha, each
/// from 0 to 1.
pub const Color = @Vector(4, f32);
const Vec2 = @Vector(2, f32);

/// A block of premultiplied pixels, row by row, whose top-left pixel is at
/// `x` and `y` of the window, in device pixels.
pub const Layer = struct {
    x: i32,
    y: i32,
    width: u32,
    height: u32,
    pixels: []Color,

    pub fn at(layer: *const Layer, column: usize, row: usize) Color {
        return layer.pixels[row * layer.width + column];
    }

    /// The pixel at a column and a row of the window, or nothing past the
    /// layer's edges.
    pub fn sample(layer: *const Layer, column: i32, row: i32) Color {
        const local_x = column - layer.x;
        const local_y = row - layer.y;
        if (local_x < 0 or local_y < 0 or local_x >= layer.width or local_y >= layer.height) return @splat(0);
        return layer.at(@intCast(local_x), @intCast(local_y));
    }
};

/// Applies `filters` in order to `layer`, at `scale` device pixels to a
/// logical pixel, a `url` as the primitives of the element of `elements` it
/// names. A list with a `url` that names none applies nothing, as
/// filter-effects-1 §FilterProperty says. `scratch` must hold as many
/// colors as the layer, and `kernel` room for the widest blur's taps.
pub fn filter(layer: *Layer, filters: []const style.Filter, elements: []const style.paint.FilterElement, scale: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    if (!style.Filter.resolves(filters, elements)) return;
    for (filters) |function| {
        switch (function) {
            .url => |id| try filter(layer, style.paint.FilterElement.find(elements, id).?.primitives, &.{}, scale, scratch, kernel, gpa),
            else => try primitive(layer, function, scale, scratch, kernel, gpa),
        }
    }
}

/// Applies one filter function or primitive to `layer`.
fn primitive(layer: *Layer, function: style.Filter, scale: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    switch (function) {
        .blur => |deviation| try blur(layer, deviation * scale, scratch, kernel, gpa),
        .drop_shadow => |cast| try dropShadow(layer, cast, scale, scratch, kernel, gpa),
        // A primitive of an element that names another element is skipped.
        .url => {},
        else => {
            const matrix = colorMatrix(function);
            for (layer.pixels) |*pixel| pixel.* = applyMatrix(matrix, pixel.*);
        },
    }
}

/// Blurs `layer` by a Gaussian of standard deviation `deviation` device
/// pixels, as `blur()` does. Past its edges the layer is transparent.
pub fn blur(layer: *Layer, deviation: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    if (!(deviation > 0)) return;
    const radius: usize = @trunc(@ceil(3 * deviation));
    kernel.clearRetainingCapacity();
    try kernel.ensureTotalCapacity(gpa, 2 * radius + 1);
    var total: f32 = 0;
    for (0..2 * radius + 1) |i| {
        const x = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(radius));
        const weight = @exp(-(x * x) / (2 * deviation * deviation));
        kernel.appendAssumeCapacity(weight);
        total += weight;
    }
    for (kernel.items) |*weight| weight.* /= total;
    const w = layer.width;
    const h = layer.height;
    const out = scratch[0..layer.pixels.len];
    // Across into the scratch, then down back into the layer.
    for (0..h) |row| {
        for (0..w) |column| {
            var sum: Color = @splat(0);
            for (kernel.items, 0..) |weight, i| {
                const from = @as(isize, @intCast(column)) + @as(isize, @intCast(i)) - @as(isize, @intCast(radius));
                if (from < 0 or from >= w) continue;
                sum += layer.pixels[row * w + @as(usize, @intCast(from))] * @as(Color, @splat(weight));
            }
            out[row * w + column] = sum;
        }
    }
    for (0..h) |row| {
        for (0..w) |column| {
            var sum: Color = @splat(0);
            for (kernel.items, 0..) |weight, i| {
                const from = @as(isize, @intCast(row)) + @as(isize, @intCast(i)) - @as(isize, @intCast(radius));
                if (from < 0 or from >= h) continue;
                sum += out[@as(usize, @intCast(from)) * w + column] * @as(Color, @splat(weight));
            }
            layer.pixels[row * w + column] = sum;
        }
    }
}

/// `drop-shadow()`: the layer's alpha, blurred, moved and colored, under the
/// layer.
fn dropShadow(layer: *Layer, cast: style.DropShadow, scale: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    const n = layer.pixels.len;
    // The scratch holds the shadow while `blur` uses its second half, so
    // it needs room for two layers.
    const shadow = scratch[n .. 2 * n];
    const dx: i32 = @round(cast.offset.x * scale);
    const dy: i32 = @round(cast.offset.y * scale);
    const tint = premultiply(cast.color);
    for (0..layer.height) |row| {
        for (0..layer.width) |column| {
            const from_x = @as(i32, @intCast(column)) - dx;
            const from_y = @as(i32, @intCast(row)) - dy;
            const inside = from_x >= 0 and from_y >= 0 and from_x < layer.width and from_y < layer.height;
            const alpha = if (inside) layer.pixels[@as(usize, @intCast(from_y)) * layer.width + @as(usize, @intCast(from_x))][3] else 0;
            shadow[row * layer.width + column] = tint * @as(Color, @splat(alpha));
        }
    }
    var shadow_layer: Layer = .{ .x = layer.x, .y = layer.y, .width = layer.width, .height = layer.height, .pixels = shadow };
    try blur(&shadow_layer, cast.blur * scale, scratch[0..n], kernel, gpa);
    for (layer.pixels, shadow) |*pixel, below| pixel.* = over(pixel.*, below);
}

/// A color matrix of filter-effects-1, four rows of five: each row gives
/// one channel of straight alpha from the four and a constant.
pub const Matrix = style.paint.ColorMatrix;

/// The matrix that does what `function` does to one color, for each
/// function but `blur`, `drop-shadow` and `url`: `feColorMatrix`'s own, or
/// the one filter-effects-1 §ShorthandEquivalents gives a function.
pub fn colorMatrix(function: style.Filter) Matrix {
    const identity: Matrix = .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, 1, 0 } };
    switch (function) {
        .color_matrix => |matrix| return matrix.*,
        .brightness => |amount| {
            const a = @max(amount, 0);
            return .{ .{ a, 0, 0, 0, 0 }, .{ 0, a, 0, 0, 0 }, .{ 0, 0, a, 0, 0 }, .{ 0, 0, 0, 1, 0 } };
        },
        .contrast => |amount| {
            const a = @max(amount, 0);
            const c = 0.5 - 0.5 * a;
            return .{ .{ a, 0, 0, 0, c }, .{ 0, a, 0, 0, c }, .{ 0, 0, a, 0, c }, .{ 0, 0, 0, 1, 0 } };
        },
        .invert => |amount| {
            const a = std.math.clamp(amount, 0, 1);
            const s = 1 - 2 * a;
            return .{ .{ s, 0, 0, 0, a }, .{ 0, s, 0, 0, a }, .{ 0, 0, s, 0, a }, .{ 0, 0, 0, 1, 0 } };
        },
        .opacity => |amount| {
            var m = identity;
            m[3][3] = std.math.clamp(amount, 0, 1);
            return m;
        },
        .grayscale => |amount| {
            const g = 1 - std.math.clamp(amount, 0, 1);
            return .{
                .{ 0.2126 + 0.7874 * g, 0.7152 - 0.7152 * g, 0.0722 - 0.0722 * g, 0, 0 },
                .{ 0.2126 - 0.2126 * g, 0.7152 + 0.2848 * g, 0.0722 - 0.0722 * g, 0, 0 },
                .{ 0.2126 - 0.2126 * g, 0.7152 - 0.7152 * g, 0.0722 + 0.9278 * g, 0, 0 },
                .{ 0, 0, 0, 1, 0 },
            };
        },
        .sepia => |amount| {
            const s = 1 - std.math.clamp(amount, 0, 1);
            return .{
                .{ 0.393 + 0.607 * s, 0.769 - 0.769 * s, 0.189 - 0.189 * s, 0, 0 },
                .{ 0.349 - 0.349 * s, 0.686 + 0.314 * s, 0.168 - 0.168 * s, 0, 0 },
                .{ 0.272 - 0.272 * s, 0.534 - 0.534 * s, 0.131 + 0.869 * s, 0, 0 },
                .{ 0, 0, 0, 1, 0 },
            };
        },
        .saturate => |amount| {
            const s = @max(amount, 0);
            return .{
                .{ 0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s, 0, 0 },
                .{ 0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s, 0, 0 },
                .{ 0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s, 0, 0 },
                .{ 0, 0, 0, 1, 0 },
            };
        },
        .hue_rotate => |degrees| {
            const radians = degrees * (std.math.tau / 360.0);
            const c = @cos(radians);
            const s = @sin(radians);
            return .{
                .{ 0.213 + c * 0.787 - s * 0.213, 0.715 - c * 0.715 - s * 0.715, 0.072 - c * 0.072 + s * 0.928, 0, 0 },
                .{ 0.213 - c * 0.213 + s * 0.143, 0.715 + c * 0.285 + s * 0.140, 0.072 - c * 0.072 - s * 0.283, 0, 0 },
                .{ 0.213 - c * 0.213 - s * 0.787, 0.715 - c * 0.715 + s * 0.715, 0.072 + c * 0.928 + s * 0.072, 0, 0 },
                .{ 0, 0, 0, 1, 0 },
            };
        },
        .blur, .drop_shadow, .url => return identity,
    }
}

/// `matrix` applied to a premultiplied color, through its straight alpha,
/// each channel clamped from 0 to 1.
pub fn applyMatrix(matrix: Matrix, color: Color) Color {
    const alpha = color[3];
    if (alpha <= 0) return @splat(0);
    const straight: [4]f32 = .{ color[0] / alpha, color[1] / alpha, color[2] / alpha, alpha };
    var out: [4]f32 = undefined;
    for (&out, matrix) |*channel, row| {
        var sum = row[4];
        for (straight, row[0..4]) |value, weight| sum += value * weight;
        channel.* = std.math.clamp(sum, 0, 1);
    }
    return .{ out[0] * out[3], out[1] * out[3], out[2] * out[3], out[3] };
}

/// How much of the pixel centered on `point` a clip path's shape covers,
/// measured in `box`, the element's border box, with corners `radii` for an
/// inset, all in device pixels, at `scale` device pixels to a logical one.
pub fn clipCoverage(shape: *const style.ClipPath, box: Box, scale: f32, point: Vec2) f32 {
    const size = box.max - box.min;
    switch (shape.*) {
        .inset => |inset| {
            const min = box.min + Vec2{ inset.left.resolve(size[0] / scale) * scale, inset.top.resolve(size[1] / scale) * scale };
            const max = box.max - Vec2{ inset.right.resolve(size[0] / scale) * scale, inset.bottom.resolve(size[1] / scale) * scale };
            const r = inset.radius;
            return roundedCoverage(.{ .min = min, .max = max }, .{ r.top_left * scale, r.top_right * scale, r.bottom_right * scale, r.bottom_left * scale }, point);
        },
        .circle => |circle| {
            const center = box.min + Vec2{ circle.center.x.resolve(size[0] / scale) * scale, circle.center.y.resolve(size[1] / scale) * scale };
            const sides = sidesFrom(box, center);
            const radius = switch (circle.radius) {
                .closest_side => @min(@min(sides[0], sides[1]), @min(sides[2], sides[3])),
                .farthest_side => @max(@max(sides[0], sides[1]), @max(sides[2], sides[3])),
                // A share of a circle's radius is of the diagonal over the
                // square root of two, css-shapes-1 §funcdef-basic-shape-circle.
                .length => |d| d.resolve(@sqrt(size[0] * size[0] + size[1] * size[1]) / std.math.sqrt2 / scale) * scale,
            };
            return std.math.clamp(radius - length(point - center) + 0.5, 0, 1);
        },
        .ellipse => |ellipse| {
            const center = box.min + Vec2{ ellipse.center.x.resolve(size[0] / scale) * scale, ellipse.center.y.resolve(size[1] / scale) * scale };
            const sides = sidesFrom(box, center);
            const radii: Vec2 = .{
                shapeRadius(ellipse.x, @min(sides[3], sides[1]), @max(sides[3], sides[1]), size[0], scale),
                shapeRadius(ellipse.y, @min(sides[0], sides[2]), @max(sides[0], sides[2]), size[1], scale),
            };
            if (!(radii[0] > 0 and radii[1] > 0)) return 0;
            return std.math.clamp(0.5 - ellipseDistance(point - center, radii), 0, 1);
        },
        .polygon => |points| return polygonCoverage(points, box, scale, point),
    }
}

/// A rectangle in device pixels.
pub const Box = struct { min: Vec2, max: Vec2 };

/// How far a point is from each side of `box`: top, right, bottom, left.
fn sidesFrom(box: Box, point: Vec2) [4]f32 {
    return .{ @abs(point[1] - box.min[1]), @abs(box.max[0] - point[0]), @abs(box.max[1] - point[1]), @abs(point[0] - box.min[0]) };
}

fn shapeRadius(radius: style.paint.ShapeRadius, closest: f32, farthest: f32, extent: f32, scale: f32) f32 {
    return switch (radius) {
        .closest_side => closest,
        .farthest_side => farthest,
        .length => |d| d.resolve(extent / scale) * scale,
    };
}

/// How much of the pixel centered on `point` a rectangle with rounded
/// corners covers, antialiased over a pixel.
fn roundedCoverage(box: Box, radii: [4]f32, point: Vec2) f32 {
    const half = (box.max - box.min) * @as(Vec2, @splat(0.5));
    if (!(half[0] > 0 and half[1] > 0)) return 0;
    const center = box.min + half;
    const from = point - center;
    const is_left = from[0] < 0;
    const radius = @min(radii[if (from[1] < 0) (if (is_left) 0 else 1) else (if (is_left) 3 else 2)], @min(half[0], half[1]));
    const q = @abs(from) - half + @as(Vec2, @splat(radius));
    const outside = length(@max(q, @as(Vec2, @splat(0))));
    const distance = outside + @min(@max(q[0], q[1]), 0) - radius;
    return std.math.clamp(0.5 - distance, 0, 1);
}

/// How much of the pixel centered on `point` a polygon covers by the
/// nonzero rule, antialiased over a pixel by the distance to its nearest
/// edge.
fn polygonCoverage(points: []const style.ClipPath.Point, box: Box, scale: f32, point: Vec2) f32 {
    if (points.len < 3) return 0;
    const size = box.max - box.min;
    var winding: i32 = 0;
    var nearest = std.math.inf(f32);
    for (points, 0..) |from_point, i| {
        const to_point = points[(i + 1) % points.len];
        const a = box.min + Vec2{ from_point.x.resolve(size[0] / scale) * scale, from_point.y.resolve(size[1] / scale) * scale };
        const b = box.min + Vec2{ to_point.x.resolve(size[0] / scale) * scale, to_point.y.resolve(size[1] / scale) * scale };
        const edge = b - a;
        const t = std.math.clamp(@reduce(.Add, (point - a) * edge) / @max(@reduce(.Add, edge * edge), 1e-12), 0, 1);
        nearest = @min(nearest, length(point - (a + edge * @as(Vec2, @splat(t)))));
        const cross = edge[0] * (point[1] - a[1]) - edge[1] * (point[0] - a[0]);
        if (a[1] <= point[1]) {
            if (b[1] > point[1] and cross > 0) winding += 1;
        } else if (b[1] <= point[1] and cross < 0) {
            winding -= 1;
        }
    }
    const signed = if (winding != 0) nearest else -nearest;
    return std.math.clamp(0.5 + signed, 0, 1);
}

/// An estimate of the signed distance from a point to an ellipse, as the
/// renderer's quads measure one.
fn ellipseDistance(from_center: Vec2, radii: Vec2) f32 {
    const k0 = length(from_center / radii);
    const k1 = length(from_center / (radii * radii));
    if (k1 == 0) return -@min(radii[0], radii[1]);
    return k0 * (k0 - 1) / k1;
}

fn length(vector: Vec2) f32 {
    return @sqrt(@reduce(.Add, vector * vector));
}

/// `source` composited over `backdrop` with `mode`, as compositing-1
/// §generalformula mixes them: where both are opaque the result is the
/// blend of the two colors, and where one is not it shows more of the
/// other.
pub fn composite(mode: style.Blend, source: Color, backdrop: Color) Color {
    if (mode == .normal) return over(source, backdrop);
    const as = source[3];
    const ab = backdrop[3];
    if (as <= 0) return backdrop;
    var out: Color = undefined;
    inline for (0..3) |i| {
        const cs = source[i] / as;
        const cb = if (ab > 0) backdrop[i] / ab else 0;
        const mixed = (1 - ab) * cs + ab * blendChannel(mode, cb, cs);
        out[i] = as * mixed + (1 - as) * backdrop[i];
    }
    out[3] = as + ab * (1 - as);
    return out;
}

/// The separable blend function `B(cb, cs)` of compositing-1 §blending.
pub fn blendChannel(mode: style.Blend, cb: f32, cs: f32) f32 {
    return switch (mode) {
        .normal => cs,
        .multiply => cb * cs,
        .screen => cb + cs - cb * cs,
        .overlay => blendChannel(.hard_light, cs, cb),
        .darken => @min(cb, cs),
        .lighten => @max(cb, cs),
        .color_dodge => if (cb == 0) 0 else if (cs >= 1) 1 else @min(1, cb / (1 - cs)),
        .color_burn => if (cb >= 1) 1 else if (cs <= 0) 0 else 1 - @min(1, (1 - cb) / cs),
        .hard_light => if (cs <= 0.5) cb * 2 * cs else blendChannel(.screen, cb, 2 * cs - 1),
        .soft_light => if (cs <= 0.5)
            cb - (1 - 2 * cs) * cb * (1 - cb)
        else soft: {
            const d = if (cb <= 0.25) ((16 * cb - 12) * cb + 4) * cb else @sqrt(cb);
            break :soft cb + (2 * cs - 1) * (d - cb);
        },
        .difference => @abs(cb - cs),
        .exclusion => cb + cs - 2 * cb * cs,
    };
}

/// The color a picture shows at the pixel centered on `point`, in device
/// pixels at `scale`: what `layer`, its group's texture, holds where the
/// picture's `to` maps back onto its `from`, mixed from the four texels
/// nearest to that point, as a linear sampler mixes them, and multiplied
/// by the picture's opacity. A picture as large as what it shows, at a
/// whole position, gives every pixel exactly its texel.
pub fn samplePicture(layer: *const Layer, shown: *const Picture, point: Vec2, scale: f32) Color {
    const at: Vec2 = shown.sourceOf(point, scale);
    // Texel `i` has its center at `i + 0.5`.
    const base = @floor(at - @as(Vec2, @splat(0.5)));
    const part = at - @as(Vec2, @splat(0.5)) - base;
    const column: i32 = @trunc(base[0]);
    const row: i32 = @trunc(base[1]);
    const top = mix(layer.sample(column, row), layer.sample(column + 1, row), part[0]);
    const bottom = mix(layer.sample(column, row + 1), layer.sample(column + 1, row + 1), part[0]);
    return mix(top, bottom, part[1]) * @as(Color, @splat(shown.opacity));
}

fn mix(a: Color, b: Color, part: f32) Color {
    return a + (b - a) * @as(Color, @splat(part));
}

/// `source`, a picture's color, composited over `backdrop` by the
/// picture's blend: source over, or `plus-lighter`, which adds the two and
/// holds each channel at 1 (compositing-2 §plus-lighter).
pub fn compositePicture(blend: Picture.Blend, source: Color, backdrop: Color) Color {
    return switch (blend) {
        .over => over(source, backdrop),
        .add => @min(source + backdrop, @as(Color, @splat(1))),
    };
}

/// Adds to `hasher` what a picture shows, so that a group around it is
/// drawn again when the picture moves or fades.
pub fn hashPicture(hasher: *std.hash.Wyhash, shown: *const Picture) void {
    hasher.update(std.mem.asBytes(&shown.from));
    hasher.update(std.mem.asBytes(&shown.to));
    hasher.update(std.mem.asBytes(&shown.opacity));
    hasher.update(std.mem.asBytes(&shown.blend));
}

pub fn over(above: Color, below: Color) Color {
    return above + below * @as(Color, @splat(1 - above[3]));
}

pub fn premultiply(color: geometry.Color) Color {
    const alpha = @as(f32, @floatFromInt(color.a)) / 255;
    return .{
        @as(f32, @floatFromInt(color.r)) / 255 * alpha,
        @as(f32, @floatFromInt(color.g)) / 255 * alpha,
        @as(f32, @floatFromInt(color.b)) / 255 * alpha,
        alpha,
    };
}

const testing = std.testing;

fn expectColor(expected: Color, actual: Color) !void {
    inline for (0..4) |i| try testing.expectApproxEqAbs(expected[i], actual[i], 1e-3);
}

test "the color functions are the matrices filter-effects-1 gives" {
    const gray: Color = .{ 0.5, 0.5, 0.5, 1 };
    try expectColor(.{ 1, 1, 1, 1 }, applyMatrix(colorMatrix(.{ .brightness = 2 }), gray));
    try expectColor(.{ 0.5, 0.5, 0.5, 1 }, applyMatrix(colorMatrix(.{ .contrast = 3 }), gray));
    try expectColor(.{ 0, 0, 0, 1 }, applyMatrix(colorMatrix(.{ .contrast = 3 }), .{ 0.25, 0.25, 0.25, 1 }));
    // A pure red turned fully gray takes red's share of the luminance.
    try expectColor(.{ 0.2126, 0.2126, 0.2126, 1 }, applyMatrix(colorMatrix(.{ .grayscale = 1 }), .{ 1, 0, 0, 1 }));
    try expectColor(.{ 0.25, 0.25, 0.25, 0.5 }, applyMatrix(colorMatrix(.{ .opacity = 0.5 }), gray));
    try expectColor(.{ 0.5, 0.5, 0.5, 1 }, applyMatrix(colorMatrix(.{ .invert = 1 }), gray));
    // Half a turn of hue leaves a gray gray.
    try expectColor(gray, applyMatrix(colorMatrix(.{ .hue_rotate = 180 }), gray));
}

test "a filter element of a blur and a color matrix that steepens alpha joins two discs with a neck once they come close" {
    // Two discs of radius 6 in a row of 48 by 20, their centers `gap`
    // apart, blurred by 3, then their alpha through 24a - 10, the matrix
    // a gooey filter of SVG takes.
    const width = 48;
    const height = 20;
    var kernel: std.ArrayList(f32) = .empty;
    defer kernel.deinit(testing.allocator);
    var scratch: [2 * width * height]Color = undefined;
    const steep: Matrix = .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, 24, -10 } };
    const elements = [_]style.paint.FilterElement{.{ .id = "goo", .primitives = &.{ .{ .blur = 3 }, .{ .color_matrix = &steep } } }};
    const filters = [_]style.Filter{.{ .url = "goo" }};
    var middles: [2]f32 = undefined;
    for ([_]f32{ 13, 30 }, &middles) |gap, *middle| {
        var pixels: [width * height]Color = undefined;
        for (&pixels, 0..) |*pixel, i| {
            const point: Vec2 = .{ @as(f32, @floatFromInt(i % width)) + 0.5, @as(f32, @floatFromInt(i / width)) + 0.5 };
            const left: Vec2 = .{ 24 - gap / 2, 10 };
            const right: Vec2 = .{ 24 + gap / 2, 10 };
            const inside = length(point - left) <= 6 or length(point - right) <= 6;
            pixel.* = if (inside) .{ 1, 1, 1, 1 } else @splat(0);
        }
        var layer: Layer = .{ .x = 0, .y = 0, .width = width, .height = height, .pixels = &pixels };
        try filter(&layer, &filters, &elements, 1, &scratch, &kernel, testing.allocator);
        middle.* = layer.at(24, 10)[3];
        // Each disc stays whole and white where the blur left it opaque
        // enough, its color kept.
        try expectColor(.{ 1, 1, 1, 1 }, layer.at(@intFromFloat(24 - gap / 2), 10));
    }
    // Close, the blurs of the two add up between them past the threshold,
    // and a neck joins them. Far apart, nothing is left between them.
    try testing.expectEqual(1, middles[0]);
    try testing.expectEqual(0, middles[1]);

    // A list that names an element the window lacks applies nothing.
    var pixels: [width * height]Color = @splat(.{ 0, 0, 0, 0.5 });
    var layer: Layer = .{ .x = 0, .y = 0, .width = width, .height = height, .pixels = &pixels };
    try filter(&layer, &.{ .{ .opacity = 0 }, .{ .url = "gone" } }, &elements, 1, &scratch, &kernel, testing.allocator);
    try expectColor(.{ 0, 0, 0, 0.5 }, layer.at(0, 0));
}

test "the blend modes mix two opaque colors as compositing-1 defines them" {
    const backdrop: Color = .{ 0.5, 0.25, 1, 1 };
    const source: Color = .{ 0.5, 0.5, 0.5, 1 };
    try expectColor(.{ 0.25, 0.125, 0.5, 1 }, composite(.multiply, source, backdrop));
    try expectColor(.{ 0.75, 0.625, 1, 1 }, composite(.screen, source, backdrop));
    try expectColor(.{ 0, 0.25, 0.5, 1 }, composite(.difference, source, backdrop));
    try expectColor(.{ 0.5, 0.25, 0.5, 1 }, composite(.darken, source, backdrop));
    // Over a transparent backdrop every mode is the source.
    try expectColor(source, composite(.multiply, source, @splat(0)));
}

test "a blur keeps what it spreads and spreads it as a Gaussian" {
    var pixels: [21 * 21]Color = @splat(@splat(0));
    pixels[10 * 21 + 10] = .{ 1, 1, 1, 1 };
    var scratch: [2 * 21 * 21]Color = undefined;
    var kernel: std.ArrayList(f32) = .empty;
    defer kernel.deinit(testing.allocator);
    var layer: Layer = .{ .x = 0, .y = 0, .width = 21, .height = 21, .pixels = &pixels };
    try blur(&layer, 2, &scratch, &kernel, testing.allocator);
    var total: f32 = 0;
    for (pixels) |pixel| total += pixel[3];
    try testing.expectApproxEqAbs(1, total, 1e-4);
    // One deviation out, a Gaussian is e^-1/2 of its peak.
    try testing.expectApproxEqAbs(@exp(@as(f32, -0.5)), pixels[10 * 21 + 12][3] / pixels[10 * 21 + 10][3], 1e-4);
}

test "a clip path's shapes cover what css-shapes-1 says" {
    const box: Box = .{ .min = .{ 0, 0 }, .max = .{ 100, 50 } };
    const circle: style.ClipPath = .{ .circle = .{} };
    // The closest side of the center is 25 away.
    try testing.expectEqual(1, clipCoverage(&circle, box, 1, .{ 50, 25 }));
    try testing.expectEqual(1, clipCoverage(&circle, box, 1, .{ 70, 25 }));
    try testing.expectEqual(0, clipCoverage(&circle, box, 1, .{ 80, 25 }));
    const inset: style.ClipPath = .{ .inset = .{ .left = .pixels(10), .top = .share(0.2) } };
    try testing.expectEqual(0, clipCoverage(&inset, box, 1, .{ 5.5, 30 }));
    try testing.expectEqual(1, clipCoverage(&inset, box, 1, .{ 12.5, 30 }));
    try testing.expectEqual(0, clipCoverage(&inset, box, 1, .{ 50, 5.5 }));
    const triangle: style.ClipPath = .{ .polygon = &.{ .{ .x = .share(0.5), .y = .{} }, .{ .x = .share(1), .y = .share(1) }, .{ .x = .{}, .y = .share(1) } } };
    try testing.expectEqual(1, clipCoverage(&triangle, box, 1, .{ 50.5, 40.5 }));
    try testing.expectEqual(0, clipCoverage(&triangle, box, 1, .{ 5.5, 5.5 }));
    const ellipse: style.ClipPath = .{ .ellipse = .{} };
    try testing.expectEqual(1, clipCoverage(&ellipse, box, 1, .{ 90.5, 25.5 }));
    try testing.expectEqual(0, clipCoverage(&ellipse, box, 1, .{ 95.5, 5.5 }));
}
