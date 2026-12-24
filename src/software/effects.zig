//! What the software renderer does to an effect group's texture: the filters
//! of filter-effects-1, the clip path shapes of css-masking-1, and the
//! blend modes of compositing-1. A layer holds premultiplied colors
//! from 0 to 1, and color filters work in straight-alpha sRGB, as browsers do.
//! The caller owns the scratch, which `scratchLength` sizes.

const std = @import("std");
const Allocator = std.mem.Allocator;
const assert = std.safety.assert;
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
/// logical pixel, a `url` as the primitives of the element it names in
/// `elements`. A `url` that names none makes the list apply nothing
/// (filter-effects-1 §FilterProperty). A blur reads `edge` past the edges of
/// the layer. `scratch` must hold `scratchLength`
/// colors, and `kernel` takes the widest blur's taps.
pub fn filter(layer: *Layer, filters: []const style.Filter, elements: []const style.paint.FilterElement, edge: Edge, scale: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    if (!style.Filter.resolves(filters, elements)) return;
    for (filters) |function| {
        switch (function) {
            .url => |id| try filter(layer, style.paint.FilterElement.find(elements, id).?.primitives, &.{}, edge, scale, scratch, kernel, gpa),
            else => try primitive(layer, function, edge, scale, scratch, kernel, gpa),
        }
    }
}

/// Applies one filter function or primitive to `layer`.
fn primitive(layer: *Layer, function: style.Filter, edge: Edge, scale: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    switch (function) {
        .blur => |deviation| try blur(layer, deviation * scale, edge, scratch, kernel, gpa),
        .drop_shadow => |cast| try dropShadow(layer, cast, scale, scratch, kernel, gpa),
        // A primitive of an element that names another element is skipped.
        .url => {},
        else => applyColors(&.{function}, layer.pixels),
    }
}

/// How many colors of scratch `filter` takes for `filters` over a layer
/// `width` by `height` at `scale`: the most that one of its functions
/// takes.
pub fn scratchLength(filters: []const style.Filter, elements: []const style.paint.FilterElement, scale: f32, width: usize, height: usize) usize {
    var most: usize = 0;
    for (filters) |function| {
        const needed = switch (function) {
            .blur => |deviation| blurLength(width, height, deviation * scale),
            // The shadow's plane, and the ring of its blur past it.
            .drop_shadow => |cast| width * height + blurLength(width, height, cast.blur * scale),
            .url => |id| if (style.paint.FilterElement.find(elements, id)) |element| scratchLength(element.primitives, &.{}, scale, width, height) else 0,
            else => 0,
        };
        most = @max(most, needed);
    }
    return most;
}

/// Applies the color functions `functions` in order to each color of
/// `colors`, each by its matrix.
pub fn applyColors(functions: []const style.Filter, colors: []Color) void {
    for (functions) |function| {
        const matrix = colorMatrix(function);
        for (colors) |*pixel| pixel.* = applyMatrix(matrix, pixel.*);
    }
}

/// What a blur reads past the edges of what it blurs.
pub const Edge = enum {
    /// Nothing, as past what an element paints.
    transparent,
    /// The same pixels mirrored at the edge, as a backdrop filter reads past
    /// the border box of its element, filter-effects-2 §BackdropFilterProperty.
    mirror,

    /// The index that `at - before`, a place in a row of `len` pixels or
    /// past its ends, has in the row mirrored at each end.
    fn mirrored(at: usize, before: usize, len: usize) usize {
        const place = @as(isize, @intCast(at)) - @as(isize, @intCast(before));
        const within: usize = @intCast(@mod(place, @as(isize, @intCast(2 * len))));
        return if (within < len) within else 2 * len - 1 - within;
    }
};

/// Blurs `layer` by a Gaussian of standard deviation `deviation` device
/// pixels, as `blur()` does, with `edge` past its edges. `scratch` must hold
/// `blurLength` colors. It runs across each row, keeping the rows within the
/// kernel's radius in a `Ring`, then down each column back into the layer.
pub fn blur(layer: *Layer, deviation: f32, edge: Edge, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    if (!(deviation > 0) or layer.pixels.len == 0) return;
    const width: usize = layer.width;
    const height: usize = layer.height;
    const taps: Taps = try .init(kernel, gpa, deviation, edge, width, height);
    const radius = taps.down.len / 2;
    var ring: Ring = .init(scratch, width, height, radius);
    for (0..height) |row| {
        while (ring.next < @min(height, row + radius + 1)) {
            blurAcross(taps.across, edge, layer.pixels[ring.next * width ..][0..width], ring.take());
        }
        ring.blurDown(taps.down, edge, height, row, 0, layer.pixels[row * width ..][0..width]);
    }
}

/// How many colors of scratch `blur` takes for a layer `width` by
/// `height` and a deviation of `deviation` device pixels: the rows of its
/// ring.
pub fn blurLength(width: usize, height: usize, deviation: f32) usize {
    if (!(deviation > 0)) return 0;
    return Ring.rowsOf(height, radiusOf(deviation)) * width;
}

/// The widest standard deviation of a blur, in device pixels, which is what
/// a pass of the Vulkan renderer holds. A wider one draws as this one does.
const max_deviation = 65535.0 / 64.0;

/// How many pixels a blur of `deviation` device pixels reaches on each
/// side: three deviations, rounded up.
fn radiusOf(deviation: f32) usize {
    return @trunc(@ceil(3 * std.math.clamp(deviation, 0, max_deviation)));
}

/// The weights of a blur's taps along a row and down a column, each from
/// the farthest one before the pixel, which is half of them away.
pub const Taps = struct {
    across: []const f32,
    down: []const f32,

    /// The weights of a Gaussian of standard deviation `deviation` device
    /// pixels, which add up to one, for a layer `width` by `height`, in
    /// `kernel`. A layer mirrored at its edges repeats after twice its size,
    /// so the taps that reach farther fold into those that do not.
    pub fn init(kernel: *std.ArrayList(f32), gpa: Allocator, deviation: f32, edge: Edge, width: usize, height: usize) Allocator.Error!Taps {
        const radius = radiusOf(deviation);
        const shown = std.math.clamp(deviation, 0, max_deviation);
        const len = 2 * radius + 1;
        const folds: [2]bool = .{ edge == .mirror and len > 2 * width, edge == .mirror and len > 2 * height };
        kernel.clearRetainingCapacity();
        try kernel.ensureTotalCapacity(gpa, len + @as(usize, if (folds[0]) 2 * width else 0) + @as(usize, if (folds[1]) 2 * height else 0));
        var total: f32 = 0;
        for (0..len) |i| {
            const x = @as(f32, @floatFromInt(i)) - @as(f32, @floatFromInt(radius));
            const weight = @exp(-(x * x) / (2 * shown * shown));
            kernel.appendAssumeCapacity(weight);
            total += weight;
        }
        for (kernel.items) |*weight| weight.* /= total;
        const whole = kernel.items[0..len];
        return .{
            .across = if (folds[0]) folded(kernel, whole, width) else whole,
            .down = if (folds[1]) folded(kernel, whole, height) else whole,
        };
    }

    /// `whole`, appended to `kernel` as the weights of `2 * size` taps, each
    /// the sum of those a multiple of `2 * size` apart.
    fn folded(kernel: *std.ArrayList(f32), whole: []const f32, size: usize) []const f32 {
        const taps = kernel.addManyAsSliceAssumeCapacity(2 * size);
        @memset(taps, 0);
        // The middle one stays in the middle.
        const before = 2 * size - (whole.len / 2 - size) % (2 * size);
        for (whole, before..) |weight, at| taps[at % taps.len] += weight;
        return taps;
    }
};

/// Blurs the row `from` across by `kernel` into `to`, as wide, with `edge`
/// past its ends. Each pixel adds its taps inside the row from the left, as
/// the way down adds its rows from the top, and then those past its ends.
pub fn blurAcross(kernel: []const f32, edge: Edge, from: []const Color, to: []Color) void {
    const radius = kernel.len / 2;
    for (to, 0..) |*out, column| {
        // The taps whose pixels are inside the row.
        const first = radius -| column;
        const end = @min(kernel.len, from.len + radius - column);
        var sum: Color = @splat(0);
        for (kernel[first..end], column + first - radius..) |weight, at| sum += from[at] * @as(Color, @splat(weight));
        if (edge == .mirror and end - first != kernel.len) {
            for (kernel[0..first], column..) |weight, at| sum += from[Edge.mirrored(at, radius, from.len)] * @as(Color, @splat(weight));
            for (kernel[end..], column + end..) |weight, at| sum += from[Edge.mirrored(at, radius, from.len)] * @as(Color, @splat(weight));
        }
        out.* = sum;
    }
}

/// The rows a blur ran across, in a ring of `rows` rows of `width` colors:
/// row `i` is in slot `i % rows` until row `i + rows` takes the slot. As tall
/// as the kernel, or as the layer when that is shorter. A row moves to the
/// next slot with no division, as in std's `deque.zig`.
pub const Ring = struct {
    colors: []Color,
    width: usize,
    rows: usize,
    /// The next row to go across, and its slot.
    next: usize = 0,
    slot: usize = 0,

    /// A ring in `scratch`, which holds `rowsOf(height, radius)` rows of
    /// `width` colors, for a layer `height` rows tall and a kernel of
    /// radius `radius`.
    pub fn init(scratch: []Color, width: usize, height: usize, radius: usize) Ring {
        const rows = rowsOf(height, radius);
        return .{ .colors = scratch[0 .. rows * width], .width = width, .rows = rows };
    }

    /// How many rows the ring of a kernel of radius `radius` holds over a
    /// layer `height` rows tall.
    pub fn rowsOf(height: usize, radius: usize) usize {
        return @min(height, 2 * radius + 1);
    }

    /// Moves on to row `row` with no row going across before it, unless the
    /// ring is past it.
    pub fn skipTo(ring: *Ring, row: usize) void {
        if (row <= ring.next) return;
        ring.next = row;
        ring.slot = row % ring.rows;
    }

    /// The slot that row `next` goes across into, which then moves on.
    pub fn take(ring: *Ring) []Color {
        const slot = ring.colors[ring.slot * ring.width ..][0..ring.width];
        ring.next += 1;
        ring.slot += 1;
        if (ring.slot == ring.rows) ring.slot = 0;
        return slot;
    }

    /// Blurs row `row` of a layer `height` rows tall down by `kernel` into
    /// `out`, from the columns of the rows across that start at `start`.
    /// Each pixel adds the rows from the top, so that a pixel gets the sum a
    /// pass down a whole plane gets, and then `edge` past the first and the
    /// last. Asserts that the ring holds every row the kernel reaches.
    pub fn blurDown(ring: *const Ring, kernel: []const f32, edge: Edge, height: usize, row: usize, start: usize, out: []Color) void {
        const radius = kernel.len / 2;
        const low = row -| radius;
        const high = @min(height, row + radius + 1);
        assert(high <= ring.next);
        assert(ring.next - low <= ring.rows);
        @memset(out, @splat(0));
        var slot = low % ring.rows;
        for (kernel[low + radius - row ..][0 .. high - low]) |weight| {
            const across = ring.colors[slot * ring.width + start ..][0..out.len];
            for (out, across) |*sum, color| sum.* += color * @as(Color, @splat(weight));
            slot += 1;
            if (slot == ring.rows) slot = 0;
        }
        if (edge == .transparent or high - low == kernel.len) return;
        // A row mirrored past an edge is no farther from this one than the
        // kernel reaches, so the ring still holds it.
        for (kernel, row..) |weight, at| {
            if (at >= low + radius and at < high + radius) continue;
            const across = ring.colors[(Edge.mirrored(at, radius, height) % ring.rows) * ring.width + start ..][0..out.len];
            for (out, across) |*sum, color| sum.* += color * @as(Color, @splat(weight));
        }
    }
};

/// A filter list that runs a row at a time over what is behind a backdrop:
/// color functions and at most one blur, with no `drop-shadow()` or `url()`.
/// A row comes out once the rows within the blur's radius went across, so no
/// plane of what is behind is kept.
pub const RowFilter = struct {
    /// The color functions before the blur, or all of them when there is no
    /// blur.
    before: []const style.Filter,
    /// The blur's standard deviation in logical pixels, or 0 for none.
    deviation: f32 = 0,
    /// The color functions after the blur.
    after: []const style.Filter = &.{},

    /// How `filters` run a row at a time, or null when they cannot.
    pub fn of(filters: []const style.Filter) ?RowFilter {
        var blur_at: ?usize = null;
        for (filters, 0..) |function, i| switch (function) {
            .blur => {
                if (blur_at != null) return null;
                blur_at = i;
            },
            .drop_shadow, .url => return null,
            else => {},
        };
        const at = blur_at orelse return .{ .before = filters };
        return .{ .before = filters[0..at], .deviation = filters[at].blur, .after = filters[at + 1 ..] };
    }

    /// How many colors of scratch a run over an area `width` by `height`
    /// at `scale` takes: the ring of its blur, and one row.
    pub fn scratchLength(row_filter: RowFilter, scale: f32, width: usize, height: usize) usize {
        return blurLength(width, height, row_filter.deviation * scale) + width;
    }
};

/// `drop-shadow()`: the layer's alpha, blurred, moved and colored, under the
/// layer.
fn dropShadow(layer: *Layer, cast: style.DropShadow, scale: f32, scratch: []Color, kernel: *std.ArrayList(f32), gpa: Allocator) Allocator.Error!void {
    const n = layer.pixels.len;
    // The shadow takes a plane of the scratch, and its blur's ring the rest.
    const shadow = scratch[0..n];
    const dx: i32 = @round(cast.offset.x * scale);
    const dy: i32 = @round(cast.offset.y * scale);
    const tint = premultiply(cast.color);
    if (cast.bend) |bend| {
        for (0..layer.height) |row| {
            for (0..layer.width) |column| {
                const x = @as(f32, @floatFromInt(layer.x + @as(i32, @intCast(column)))) + 0.5;
                const y = @as(f32, @floatFromInt(layer.y + @as(i32, @intCast(row)))) + 0.5;
                const from = bend.apply(x / scale, y / scale);
                const alpha = if (from[2] > 0) alphaAt(layer, .{ from[0] / from[2] * scale, from[1] / from[2] * scale }) else 0;
                shadow[row * layer.width + column] = tint * @as(Color, @splat(alpha));
            }
        }
    } else for (0..layer.height) |row| {
        for (0..layer.width) |column| {
            const from_x = @as(i32, @intCast(column)) - dx;
            const from_y = @as(i32, @intCast(row)) - dy;
            const inside = from_x >= 0 and from_y >= 0 and from_x < layer.width and from_y < layer.height;
            const alpha = if (inside) layer.pixels[@as(usize, @intCast(from_y)) * layer.width + @as(usize, @intCast(from_x))][3] else 0;
            shadow[row * layer.width + column] = tint * @as(Color, @splat(alpha));
        }
    }
    var shadow_layer: Layer = .{ .x = layer.x, .y = layer.y, .width = layer.width, .height = layer.height, .pixels = shadow };
    try blur(&shadow_layer, cast.blur * scale, .transparent, scratch[n..], kernel, gpa);
    for (layer.pixels, shadow) |*pixel, below| pixel.* = over(pixel.*, below);
}

/// The alpha of `layer` at `at`, in device pixels of the window, mixed from
/// the four pixels whose centers are nearest, with nothing past its edges.
fn alphaAt(layer: *const Layer, at: Vec2) f32 {
    const first = @floor(at - @as(Vec2, @splat(0.5)));
    const part = at - @as(Vec2, @splat(0.5)) - first;
    const low = Vec2{ @floatFromInt(layer.x), @floatFromInt(layer.y) } - @as(Vec2, @splat(1));
    const high = low + Vec2{ @floatFromInt(layer.width), @floatFromInt(layer.height) } + @as(Vec2, @splat(1));
    if (!@reduce(.And, first >= low) or !@reduce(.And, first < high)) return 0;
    const x: i32 = @trunc(first[0]);
    const y: i32 = @trunc(first[1]);
    const top = std.math.lerp(layer.sample(x, y)[3], layer.sample(x + 1, y)[3], part[0]);
    const bottom = std.math.lerp(layer.sample(x, y + 1)[3], layer.sample(x + 1, y + 1)[3], part[0]);
    return std.math.lerp(top, bottom, part[1]);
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
            const radius = circle.radius.ofCircle(unscaled(center - box.min, scale), .{ .w = size[0] / scale, .h = size[1] / scale }) * scale;
            return std.math.clamp(radius - length(point - center) + 0.5, 0, 1);
        },
        .ellipse => |ellipse| {
            const center = box.min + Vec2{ ellipse.center.x.resolve(size[0] / scale) * scale, ellipse.center.y.resolve(size[1] / scale) * scale };
            const at = unscaled(center - box.min, scale);
            const logical: geometry.Size = .{ .w = size[0] / scale, .h = size[1] / scale };
            const radii: Vec2 = .{ ellipse.x.ofEllipse(false, at, logical) * scale, ellipse.y.ofEllipse(true, at, logical) * scale };
            if (!(radii[0] > 0 and radii[1] > 0)) return 0;
            return std.math.clamp(0.5 - ellipseDistance(point - center, radii), 0, 1);
        },
        .polygon => |points| return polygonCoverage(points, box, scale, point),
    }
}

/// A rectangle in device pixels.
pub const Box = struct { min: Vec2, max: Vec2 };

fn unscaled(vector: Vec2, scale: f32) geometry.Point {
    return .{ .x = vector[0] / scale, .y = vector[1] / scale };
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
    if (mode == .plus_lighter) return compositePicture(.add, source, backdrop);
    const as = source[3];
    const ab = backdrop[3];
    if (as <= 0) return backdrop;
    var out: Color = undefined;
    const top: Rgb = .{ source[0] / as, source[1] / as, source[2] / as };
    const under: Rgb = if (ab > 0) .{ backdrop[0] / ab, backdrop[1] / ab, backdrop[2] / ab } else @splat(0);
    const blended = blend(mode, under, top);
    inline for (0..3) |i| {
        const mixed = (1 - ab) * top[i] + ab * blended[i];
        out[i] = as * mixed + (1 - as) * backdrop[i];
    }
    out[3] = as + ab * (1 - as);
    return out;
}

const Rgb = @Vector(3, f32);

/// The blend function `B(cb, cs)` of compositing-1 §blending.
fn blend(mode: style.Blend, cb: Rgb, cs: Rgb) Rgb {
    return switch (mode) {
        .hue => withLuminosity(withSaturation(cs, saturationOf(cb)), luminosityOf(cb)),
        .saturation => withLuminosity(withSaturation(cb, saturationOf(cs)), luminosityOf(cb)),
        .color => withLuminosity(cs, luminosityOf(cb)),
        .luminosity => withLuminosity(cb, luminosityOf(cs)),
        else => .{ blendChannel(mode, cb[0], cs[0]), blendChannel(mode, cb[1], cs[1]), blendChannel(mode, cb[2], cs[2]) },
    };
}

fn luminosityOf(color: Rgb) f32 {
    return @reduce(.Add, color * Rgb{ 0.3, 0.59, 0.11 });
}

fn saturationOf(color: Rgb) f32 {
    return @reduce(.Max, color) - @reduce(.Min, color);
}

/// `color` moved to `luminosity`, and toward gray as far as that takes a
/// channel out of range: `SetLum` of compositing-1 §blendingnonseparable.
fn withLuminosity(color: Rgb, luminosity: f32) Rgb {
    const l: Rgb = @splat(luminosity);
    const moved = color + (l - @as(Rgb, @splat(luminosityOf(color))));
    const low = @reduce(.Min, moved);
    const high = @reduce(.Max, moved);
    var clipped = moved;
    if (low < 0) clipped = l + (clipped - l) * @as(Rgb, @splat(luminosity / (luminosity - low)));
    if (high > 1) clipped = l + (clipped - l) * @as(Rgb, @splat((1 - luminosity) / (high - luminosity)));
    return clipped;
}

/// `color` with its channels stretched to `saturation`: `SetSat` of
/// compositing-1 §blendingnonseparable.
fn withSaturation(color: Rgb, saturation: f32) Rgb {
    const range = saturationOf(color);
    if (range <= 0) return @splat(0);
    return (color - @as(Rgb, @splat(@reduce(.Min, color)))) * @as(Rgb, @splat(saturation / range));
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
        // These mix the channels of a color together, as `composite` has them.
        .hue, .saturation, .color, .luminosity, .plus_lighter, .isolate => unreachable,
    };
}

/// The color a picture shows at the pixel centered on `point`, in device
/// pixels at `scale`: what `layer` holds where the picture's `to` maps back
/// onto its `from`, mixed from the four nearest texels as a linear sampler
/// does, times the picture's opacity.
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
pub fn compositePicture(how: Picture.Blend, source: Color, backdrop: Color) Color {
    return switch (how) {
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
        try filter(&layer, &filters, &elements, .transparent, 1, &scratch, &kernel, testing.allocator);
        middle.* = layer.at(24, 10)[3];
        try expectColor(.{ 1, 1, 1, 1 }, layer.at(@intFromFloat(24 - gap / 2), 10));
    }
    // Close, the blurs of the two add up between them past the threshold,
    // and a neck joins them. Far apart, nothing is left between them.
    try testing.expectEqual(1, middles[0]);
    try testing.expectEqual(0, middles[1]);

    var pixels: [width * height]Color = @splat(.{ 0, 0, 0, 0.5 });
    var layer: Layer = .{ .x = 0, .y = 0, .width = width, .height = height, .pixels = &pixels };
    try filter(&layer, &.{ .{ .opacity = 0 }, .{ .url = "gone" } }, &elements, .transparent, 1, &scratch, &kernel, testing.allocator);
    try expectColor(.{ 0, 0, 0, 0.5 }, layer.at(0, 0));
}

test "the blend modes mix two opaque colors as compositing-1 defines them" {
    const backdrop: Color = .{ 0.5, 0.25, 1, 1 };
    const source: Color = .{ 0.5, 0.5, 0.5, 1 };
    try expectColor(.{ 0.25, 0.125, 0.5, 1 }, composite(.multiply, source, backdrop));
    try expectColor(.{ 0.75, 0.625, 1, 1 }, composite(.screen, source, backdrop));
    try expectColor(.{ 0, 0.25, 0.5, 1 }, composite(.difference, source, backdrop));
    try expectColor(.{ 0.5, 0.25, 0.5, 1 }, composite(.darken, source, backdrop));
    try expectColor(source, composite(.multiply, source, @splat(0)));
}

test "the modes that mix channels take the hue, the saturation or the luminosity of one color, and plus-lighter adds the two" {
    const backdrop: Color = .{ 0.2, 0.4, 0.6, 1 };
    const source: Color = .{ 1, 0, 0, 1 };
    try expectColor(.{ 0.642, 0.242, 0.242, 1 }, composite(.hue, source, backdrop));
    try expectColor(.{ 0, 0.446914, 0.893827, 1 }, composite(.saturation, source, backdrop));
    try expectColor(.{ 1, 0.088571, 0.088571, 1 }, composite(.color, source, backdrop));
    try expectColor(.{ 0.138, 0.338, 0.538, 1 }, composite(.luminosity, source, backdrop));
    try expectColor(.{ 1, 0.4, 0.6, 1 }, composite(.plus_lighter, source, backdrop));
    try expectColor(.{ 0.3, 0.2, 0.1, 0.75 }, composite(.plus_lighter, .{ 0.2, 0, 0.1, 0.25 }, .{ 0.1, 0.2, 0, 0.5 }));
}

test "a blur keeps what it spreads and spreads it as a Gaussian" {
    var pixels: [21 * 21]Color = @splat(@splat(0));
    pixels[10 * 21 + 10] = .{ 1, 1, 1, 1 };
    var scratch: [2 * 21 * 21]Color = undefined;
    var kernel: std.ArrayList(f32) = .empty;
    defer kernel.deinit(testing.allocator);
    var layer: Layer = .{ .x = 0, .y = 0, .width = 21, .height = 21, .pixels = &pixels };
    try blur(&layer, 2, .transparent, &scratch, &kernel, testing.allocator);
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

/// A blur over a whole plane of scratch, across and then down, with every
/// tap of the kernel, which the ring must match to the bit past the edges of
/// a transparent layer.
fn blurPlane(layer: *Layer, deviation: f32, edge: Edge, plane: []Color, kernel: *std.ArrayList(f32)) !void {
    const w = layer.width;
    const h = layer.height;
    const taps: Taps = try .init(kernel, testing.allocator, deviation, .transparent, w, h);
    const radius = taps.across.len / 2;
    for (0..h) |row| {
        for (0..w) |column| {
            var sum: Color = @splat(0);
            for (taps.across, 0..) |weight, i| {
                var from = @as(isize, @intCast(column)) + @as(isize, @intCast(i)) - @as(isize, @intCast(radius));
                if (edge == .mirror) from = reflected(from, w);
                if (from < 0 or from >= w) continue;
                sum += layer.pixels[row * w + @as(usize, @intCast(from))] * @as(Color, @splat(weight));
            }
            plane[row * w + column] = sum;
        }
    }
    for (0..h) |row| {
        for (0..w) |column| {
            var sum: Color = @splat(0);
            for (taps.across, 0..) |weight, i| {
                var from = @as(isize, @intCast(row)) + @as(isize, @intCast(i)) - @as(isize, @intCast(radius));
                if (edge == .mirror) from = reflected(from, h);
                if (from < 0 or from >= h) continue;
                sum += plane[@as(usize, @intCast(from)) * w + column] * @as(Color, @splat(weight));
            }
            layer.pixels[row * w + column] = sum;
        }
    }
}

/// `place` turned back at each edge of `len` pixels until it is inside.
fn reflected(place: isize, len: u32) isize {
    var at = place;
    while (at < 0 or at >= len) at = if (at < 0) -1 - at else 2 * @as(isize, len) - 1 - at;
    return at;
}

test "a blur that keeps a ring of rows gives the bits that a blur over a plane gives" {
    const gpa = testing.allocator;
    var prng: std.Random.DefaultPrng = .init(0x72696e67);
    const random = prng.random();
    var kernel: std.ArrayList(f32) = .empty;
    defer kernel.deinit(gpa);
    for ([_][2]u32{ .{ 7, 3 }, .{ 30, 40 }, .{ 64, 9 }, .{ 13, 100 } }) |size| {
        for ([_]struct { f32, Edge }{ .{ 0.4, .transparent }, .{ 1, .transparent }, .{ 2.5, .transparent }, .{ 6, .transparent }, .{ 0.4, .mirror }, .{ 2.5, .mirror }, .{ 6, .mirror }, .{ 30, .mirror } }) |pair| {
            const deviation, const edge = pair;
            const count = size[0] * size[1];
            const pixels = try gpa.alloc(Color, count);
            defer gpa.free(pixels);
            for (pixels) |*pixel| {
                const alpha = random.float(f32);
                pixel.* = .{ random.float(f32) * alpha, random.float(f32) * alpha, random.float(f32) * alpha, alpha };
            }
            const expected = try gpa.dupe(Color, pixels);
            defer gpa.free(expected);
            const plane = try gpa.alloc(Color, count);
            defer gpa.free(plane);
            var by_plane: Layer = .{ .x = 0, .y = 0, .width = size[0], .height = size[1], .pixels = expected };
            try blurPlane(&by_plane, deviation, edge, plane, &kernel);

            const ring = try gpa.alloc(Color, blurLength(size[0], size[1], deviation));
            defer gpa.free(ring);
            var by_ring: Layer = .{ .x = 0, .y = 0, .width = size[0], .height = size[1], .pixels = pixels };
            try blur(&by_ring, deviation, edge, ring, &kernel, gpa);
            // A mirrored layer adds its taps in another order.
            if (edge == .mirror) {
                for (expected, pixels) |a, b| try testing.expect(@reduce(.And, @abs(a - b) < @as(Color, @splat(1e-5))));
            } else {
                try testing.expectEqualSlices(u8, std.mem.sliceAsBytes(expected), std.mem.sliceAsBytes(pixels));
            }
            if (size[1] > 2 * radiusOf(deviation) + 1) try testing.expect(ring.len < count);
        }
    }
}
