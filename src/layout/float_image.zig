//! The shape that an image gives a float (css-shapes-1 §shapes-from-image):
//! the pixels more opaque than `shape-image-threshold` of the image drawn over
//! the content box. Layout reads the pixels of a picture from `Pictures`, which
//! `gather` fills before a layout of a tape that names one.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Io = std.Io;
const geometry = @import("../geometry.zig");
const composed_image = @import("../scene/composed_image.zig");
const layers = @import("../scene/layers.zig");
const paint = @import("../style/paint.zig");
const scene = @import("../scene.zig");
const scratchOf = @import("float.zig").scratchOf;
const Tape = @import("../Tape.zig");
const Wake = @import("../input/Wake.zig");
const Point = geometry.Point;
const Rect = geometry.Rect;
const Size = geometry.Size;

/// The pictures that the floats of a tape take their shapes from.
pub const Pictures = struct {
    /// Those that are ready.
    ready: std.ArrayList(Picture) = .empty,
    /// The scale of the window, by which an `image-set()` chooses.
    scale: f32 = 1,

    pub const empty: Pictures = .{};

    pub const Picture = struct {
        /// How the sheet names it, a `picture` or a `url`.
        name: paint.Image,
        index: u32,
        generation: u32,
        width: u32,
        height: u32,
        /// Row by row, RGBA8.
        pixels: []const u8,
    };

    pub fn deinit(pictures: *Pictures, gpa: Allocator) void {
        pictures.ready.deinit(gpa);
        pictures.* = undefined;
    }

    fn find(pictures: *const Pictures, name: paint.Image) ?*const Picture {
        for (pictures.ready.items) |*picture| {
            const is_named = switch (name) {
                .picture => |handle| picture.name == .picture and picture.name.picture == handle,
                .url => |url| picture.name == .url and std.mem.eql(u8, picture.name.url, url),
                else => false,
            };
            if (is_named) return picture;
        }
        return null;
    }

    /// Whether `image` draws something: a picture draws once it is ready, and
    /// one that failed never does.
    pub fn draws(pictures: *const Pictures, image: paint.Image) bool {
        const chosen = image.resolved(pictures.scale);
        return chosen.resolution > 0 and switch (chosen.image) {
            .none, .set => false,
            .linear, .radial, .conic => true,
            .picture, .url => pictures.find(chosen.image) != null,
            .composed => |composed| switch (composed.*) {
                .filter => |filtered| pictures.draws(filtered.image),
                .cross_fade => |all| for (all) |faded| {
                    if (!pictures.draws(faded.image)) break false;
                } else true,
                .fallback => true,
                .placed => |placed| pictures.draws(placed.image),
                .calculated => true,
            },
        };
    }

    /// Adds which pixels the pictures of `image` have to `hasher`.
    pub fn hash(pictures: *const Pictures, hasher: *std.hash.Wyhash, image: paint.Image) void {
        const chosen = image.resolved(pictures.scale).image;
        switch (chosen) {
            .none, .set, .linear, .radial, .conic => {},
            .picture, .url => if (pictures.find(chosen)) |picture| {
                hasher.update(std.mem.asBytes(&picture.index));
                hasher.update(std.mem.asBytes(&picture.generation));
            },
            .composed => |composed| switch (composed.*) {
                .filter => |filtered| pictures.hash(hasher, filtered.image),
                .cross_fade => |all| for (all) |faded| pictures.hash(hasher, faded.image),
                .fallback => |backed| pictures.hash(hasher, backed.image),
                .placed => |placed| pictures.hash(hasher, placed.image),
                .calculated => {},
            },
        }
    }

    /// How many pixels `image` has across and down where it is drawn `size`
    /// large: one for each of layout, or those of a picture that has fewer.
    fn gridOf(pictures: *const Pictures, image: paint.Image, size: Size) [2]usize {
        const columns: usize = @trunc(@ceil(size.w));
        const rows: usize = @trunc(@ceil(size.h));
        const picture = pictures.find(image.resolved(pictures.scale).image) orelse return .{ columns, rows };
        return .{ @min(columns, picture.width), @min(rows, picture.height) };
    }

    /// Adds the pictures of `image` that are ready, and has the view with `key`
    /// told when the others arrive.
    fn add(pictures: *Pictures, target: *scene.Scene, gpa: Allocator, io: Io, wake: ?*Wake, image: paint.Image, key: Tape.Key) Allocator.Error!void {
        const store = &target.images;
        const chosen = image.resolved(target.scale).image;
        const found = switch (chosen) {
            .none, .set, .linear, .radial, .conic => return,
            .picture => |handle| store.find(handle) orelse return,
            .url => |url| try store.named(gpa, io, wake, url, .from_image),
            .composed => |composed| switch (composed.*) {
                .filter => |filtered| return pictures.add(target, gpa, io, wake, filtered.image, key),
                .cross_fade => |all| {
                    for (all) |faded| try pictures.add(target, gpa, io, wake, faded.image, key);
                    return;
                },
                .fallback => |backed| return pictures.add(target, gpa, io, wake, backed.image, key),
                .placed => |placed| return pictures.add(target, gpa, io, wake, placed.image, key),
                .calculated => return,
            },
        };
        switch (store.at(found).state) {
            .loading => return store.wait(gpa, found, key),
            .ready => {},
            else => return,
        }
        // An animated picture gives the shape of its first frame.
        const index = try store.stillOf(gpa, found);
        const picture = store.at(index);
        try pictures.ready.append(gpa, .{
            .name = chosen,
            .index = index,
            .generation = picture.generation,
            .width = picture.width,
            .height = picture.height,
            .pixels = picture.pixels,
        });
    }
};

/// Finds the pictures that the shapes of the floats of `tape` name, before a
/// layout of the tape reads them. One that the store of `target` has not starts
/// to load, and the view with `key` runs again once it arrives. Out of line, as
/// few tapes name one.
pub noinline fn gather(target: *scene.Scene, gpa: Allocator, io: Io, wake: ?*Wake, tape: *Tape, key: Tape.Key) Allocator.Error!void {
    const pictures = &(try scratchOf(tape.layout_scratch.?)).shapes.pictures;
    pictures.ready.clearRetainingCapacity();
    pictures.scale = target.scale;
    for (tape.rare_layouts.items) |*record| {
        const lengths = tape.lengthsOf(record) orelse continue;
        const shape = lengths.float_shape orelse continue;
        if (record.float != .none and shape.outside == .image) try pictures.add(target, gpa, io, wake, shape.outside.image, key);
    }
}

/// The way that a line of pixels runs.
pub const Axis = enum { across, down };

/// Appends the first and the last edge of the pixels of `image`, drawn over
/// `area`, that are more opaque than `threshold`, along the lines of pixels
/// that run `axis`, for each run of lines where they are the same.
pub fn appendEdges(gpa: Allocator, edges: *std.ArrayList([2]Point), pictures: *const Pictures, image: paint.Image, area: Rect, threshold: f32, axis: Axis) Allocator.Error!void {
    if (!(area.w > 0 and area.h > 0)) return;
    const size: Size = .{ .w = area.w, .h = area.h };
    const grid = pictures.gridOf(image, size);
    const columns, const rows = if (axis == .across) grid else .{ grid[1], grid[0] };
    const row = try gpa.alloc(f32, columns);
    defer gpa.free(row);
    const length, const depth = if (axis == .across) .{ size.w, size.h } else .{ size.h, size.w };
    const cell: Size = .{ .w = length / @as(f32, @floatFromInt(columns)), .h = depth / @as(f32, @floatFromInt(rows)) };
    var run: ?[2]usize = null;
    var first: usize = 0;
    for (0..rows + 1) |y| {
        const next = if (y == rows) null else next: {
            @memset(row, 0);
            fillRow(row, pictures, image, 1, .{ .axis = axis, .off = (@as(f32, @floatFromInt(y)) + 0.5) * cell.h }, size);
            break :next opaqueRun(row, threshold);
        };
        if (std.meta.eql(next, run)) continue;
        if (run) |ends| for (ends) |column| {
            const along = @as(f32, @floatFromInt(column)) * cell.w;
            const from = @as(f32, @floatFromInt(first)) * cell.h;
            const to = @as(f32, @floatFromInt(y)) * cell.h;
            try edges.append(gpa, switch (axis) {
                .across => .{ .{ .x = area.x + along, .y = area.y + from }, .{ .x = area.x + along, .y = area.y + to } },
                .down => .{ .{ .x = area.x + from, .y = area.y + along }, .{ .x = area.x + to, .y = area.y + along } },
            });
        };
        run = next;
        first = y;
    }
}

/// The columns from the first pixel of `row` more opaque than `threshold` to
/// past the last one, or null for none. A pixel has eight bits of alpha.
fn opaqueRun(row: []const f32, threshold: f32) ?[2]usize {
    var first: usize = 0;
    while (first < row.len and !isOpaque(row[first], threshold)) first += 1;
    if (first == row.len) return null;
    var end = row.len;
    while (!isOpaque(row[end - 1], threshold)) end -= 1;
    return .{ first, end };
}

fn isOpaque(alpha: f32, threshold: f32) bool {
    return @round(alpha * 255) > threshold * 255;
}

/// A line of pixels whose middles lie `off` from the edge it runs along, the
/// top of the image or its left.
const Row = struct {
    axis: Axis,
    off: f32,

    /// The middle of the pixel at `index` of the `count` along the line.
    fn point(row: Row, index: usize, count: usize, size: Size) Point {
        const share = (@as(f32, @floatFromInt(index)) + 0.5) / @as(f32, @floatFromInt(count));
        return switch (row.axis) {
            .across => .{ .x = share * size.w, .y = row.off },
            .down => .{ .x = row.off, .y = share * size.h },
        };
    }
};

/// Adds `share` of the alpha of each pixel of `image` to `row`, the pixels of
/// `line` in a box of `size`.
fn fillRow(row: []f32, pictures: *const Pictures, image: paint.Image, share: f32, line: Row, size: Size) void {
    const chosen = image.resolved(pictures.scale).image;
    switch (chosen) {
        .none, .set => {},
        .linear, .radial, .conic => fillRamp(row, chosen, share, line, size),
        .picture, .url => {
            const picture = pictures.find(chosen) orelse return;
            const length, const depth, const extent = switch (line.axis) {
                .across => .{ picture.width, picture.height, size.h },
                .down => .{ picture.height, picture.width, size.w },
            };
            const off: usize = @min(@as(u32, @trunc(line.off / extent * @as(f32, @floatFromInt(depth)))), depth - 1);
            for (row, 0..) |*alpha, i| {
                const along = (2 * i + 1) * length / (2 * row.len);
                const texel = if (line.axis == .across) off * picture.width + along else along * picture.width + off;
                alpha.* += share * @as(f32, @floatFromInt(picture.pixels[texel * 4 + 3])) / 255;
            }
        },
        .composed => |composed| switch (composed.*) {
            .filter => |filtered| {
                var left = share;
                for (filtered.filter) |filter| if (filter == .opacity) {
                    left *= filter.opacity;
                };
                fillRow(row, pictures, filtered.image, left, line, size);
            },
            .cross_fade => |all| for (all) |faded| fillRow(row, pictures, faded.image, share * faded.share(), line, size),
            .fallback => |backed| if (pictures.draws(backed.image)) fillRow(row, pictures, backed.image, share, line, size) else {
                for (row) |*alpha| alpha.* += share * alphaOf(backed.color[0]);
            },
            .placed => |placed| fillRow(row, pictures, placed.image, share, line, size),
            .calculated => |*calculated| {
                var stops: [layers.max_stops]paint.Stop = undefined;
                fillRamp(row, composed_image.resolved(calculated, size, &stops), share, line, size);
            },
        },
    }
}

/// `fillRow` for a gradient, whose alpha goes straight from stop to stop in
/// every color space (css-color-4 §interpolation-alpha), but for a hint between
/// them (css-images-4 §color-transition-hint).
fn fillRamp(row: []f32, image: paint.Image, share: f32, line: Row, size: Size) void {
    const stops = switch (image) {
        inline .linear, .radial, .conic => |gradient| gradient.stops,
        else => unreachable,
    };
    if (stops.len == 0) return;
    const tile: Rect = .{ .x = 0, .y = 0, .w = size.w, .h = size.h };
    const Ramp = union(enum) {
        linear: struct { direction: Point, length: f32 },
        radial: struct { center: Point, radii: [2]f32 },
        conic: struct { center: Point, from: f32 },
    };
    const ramp: Ramp, const is_repeating = switch (image) {
        .linear => |gradient| linear: {
            const radians = std.math.degreesToRadians(gradient.angleIn(size.w, size.h));
            const direction: Point = .{ .x = @sin(radians), .y = -@cos(radians) };
            break :linear .{ .{ .linear = .{ .direction = direction, .length = layers.lineLength(direction, tile) } }, gradient.repeating };
        },
        .radial => |gradient| radial: {
            const center = layers.centerOf(gradient.center, size.w, size.h);
            break :radial .{ .{ .radial = .{ .center = center, .radii = layers.radiiOf(gradient, center, tile) } }, gradient.repeating };
        },
        .conic => |gradient| .{ .{ .conic = .{ .center = layers.centerOf(gradient.center, size.w, size.h), .from = gradient.from / 360 } }, gradient.repeating },
        else => unreachable,
    };
    var places: [layers.max_stops]f32 = undefined;
    const placed = layers.place(stops, switch (ramp) {
        .linear => |linear| linear.length,
        .radial => |radial| radial.radii[0],
        .conic => 360,
    }, &places);
    const last = placed[placed.len - 1];
    const period = last - placed[0];
    for (row, 0..) |*alpha, column| {
        const at = line.point(column, row.len, size);
        var t = switch (ramp) {
            .linear => |linear| ((at.x - size.w / 2) * linear.direction.x + (at.y - size.h / 2) * linear.direction.y) / linear.length + 0.5,
            .radial => |radial| std.math.hypot((at.x - radial.center.x) / radial.radii[0], (at.y - radial.center.y) / radial.radii[1]),
            .conic => |conic| turn: {
                const turn = std.math.atan2(at.x - conic.center.x, conic.center.y - at.y) / std.math.tau - conic.from;
                break :turn turn - @floor(turn);
            },
        };
        if (is_repeating) t = if (period > 1e-4) placed[0] + @mod(t - placed[0], period) else last;
        alpha.* += share * alphaAt(stops[0..placed.len], placed, t);
    }
}

/// The alpha `t` along a gradient whose `stops` are at `placed`.
fn alphaAt(stops: []const paint.Stop, placed: []const f32, t: f32) f32 {
    var next: usize = 0;
    while (next < stops.len and placed[next] <= t) next += 1;
    if (next == 0) return alphaOf(stops[0]);
    if (next == stops.len) return alphaOf(stops[stops.len - 1]);
    // A hint has a color stop on each side of it.
    const from = if (stops[next - 1].is_hint) next - 2 else next - 1;
    const to = if (stops[next].is_hint) next + 1 else next;
    const length = placed[to] - placed[from];
    var mixed = if (length > 0) (t - placed[from]) / length else 1;
    if (to - from == 2) {
        const middle = (placed[from + 1] - placed[from]) / length;
        mixed = if (middle <= 0) 1 else if (middle >= 1) 0 else std.math.pow(f32, mixed, @log(0.5) / @log(middle));
    }
    return alphaOf(stops[from]) + (alphaOf(stops[to]) - alphaOf(stops[from])) * mixed;
}

fn alphaOf(stop: paint.Stop) f32 {
    return @as(f32, @floatFromInt(stop.color.a)) / 255;
}

const testing = std.testing;

/// The edges of `image` drawn over a box of `size` at the origin.
fn testEdges(pictures: *const Pictures, image: paint.Image, size: Size, threshold: f32, axis: Axis) ![]const [2]Point {
    var edges: std.ArrayList([2]Point) = .empty;
    errdefer edges.deinit(testing.allocator);
    try appendEdges(testing.allocator, &edges, pictures, image, .{ .w = size.w, .h = size.h }, threshold, axis);
    return edges.toOwnedSlice(testing.allocator);
}

fn expectEdges(expected: []const [2]Point, pictures: *const Pictures, image: paint.Image, size: Size, threshold: f32) !void {
    return expectEdgesAlong(.across, expected, pictures, image, size, threshold);
}

fn expectEdgesAlong(axis: Axis, expected: []const [2]Point, pictures: *const Pictures, image: paint.Image, size: Size, threshold: f32) !void {
    const edges = try testEdges(pictures, image, size, threshold, axis);
    defer testing.allocator.free(edges);
    try testing.expectEqualSlices([2]Point, expected, edges);
}

fn down(x: f32, top: f32, bottom: f32) [2]Point {
    return .{ .{ .x = x, .y = top }, .{ .x = x, .y = bottom } };
}

fn across(y: f32, left: f32, right: f32) [2]Point {
    return .{ .{ .x = left, .y = y }, .{ .x = right, .y = y } };
}

fn black(alpha: u8, at: ?paint.Distance) paint.Stop {
    return .{ .color = .{ .r = 0, .g = 0, .b = 0, .a = alpha }, .at = at };
}

test "a gradient gives the shape of its pixels past the threshold (css-shapes-1 §shape-image-threshold-property)" {
    const size: Size = .{ .w = 100, .h = 20 };
    const fading: paint.Image = .{ .linear = .{ .angle = 90, .stops = &.{ black(255, null), black(0, null) } } };
    try expectEdges(&.{ down(0, 0, 20), down(100, 0, 20) }, &.empty, fading, size, 0);
    try expectEdges(&.{ down(0, 0, 20), down(50, 0, 20) }, &.empty, fading, size, 0.5);
    try expectEdges(&.{}, &.empty, fading, size, 1);
    const hard: paint.Image = .{ .linear = .{ .angle = 180, .stops = &.{ black(0, .pixels(5)), black(255, .pixels(5)) } } };
    try expectEdges(&.{ down(0, 5, 20), down(100, 5, 20) }, &.empty, hard, size, 0.9);
    // A hint half way to the clear end puts half of the alpha there.
    const hinted: paint.Image = .{ .linear = .{ .angle = 90, .stops = &.{ black(255, null), .hint(.share(0.25)), black(0, null) } } };
    try expectEdges(&.{ down(0, 0, 20), down(25, 0, 20) }, &.empty, hinted, size, 0.5);
    // Two stripes of each ten pixels, whose last one ends ten from the right.
    const striped: paint.Image = .{ .linear = .{ .angle = 90, .repeating = true, .stops = &.{ black(255, .pixels(0)), black(255, .pixels(10)), black(0, .pixels(10)), black(0, .pixels(20)) } } };
    try expectEdges(&.{ down(0, 0, 20), down(90, 0, 20) }, &.empty, striped, size, 0.5);
}

test "a radial and a conic gradient give the shape that they draw" {
    const size: Size = .{ .w = 40, .h = 40 };
    const disk: paint.Image = .{ .radial = .{ .circle = true, .extent = .closest_side, .stops = &.{ black(255, .share(1)), black(0, .share(1)) } } };
    const edges = try testEdges(&.empty, disk, size, 0, .across);
    defer testing.allocator.free(edges);
    var left: f32 = 40;
    for (edges) |edge| left = @min(left, edge[0].x);
    try testing.expectEqual(0, left);
    // The first row, half a pixel down, is 2 * sqrt(20 * 20 - 19.5 * 19.5) wide.
    try testing.expectEqual(16, edges[0][0].x);
    try testing.expectEqual(24, edges[1][0].x);
    const quarter: paint.Image = .{ .conic = .{ .stops = &.{ black(255, .share(0.25)), black(0, .share(0.25)) } } };
    try expectEdges(&.{ down(20, 0, 20), down(40, 0, 20) }, &.empty, quarter, size, 0);
}

test "a picture gives the shape of its pixels stretched over the content box (css-shapes-1 §shapes-from-image)" {
    // Three texels across and two down, the middle one half clear.
    const pixels = [_]u8{ 0, 0, 0, 0 } ++ [_]u8{ 9, 9, 9, 128 } ++ [_]u8{ 9, 9, 9, 255 } ++
        [_]u8{ 9, 9, 9, 255 } ++ [_]u8{ 0, 0, 0, 0 } ++ [_]u8{ 0, 0, 0, 0 };
    var pictures: Pictures = .empty;
    defer pictures.deinit(testing.allocator);
    const image: paint.Image = .{ .url = "shape.png" };
    try testing.expect(!pictures.draws(image));
    try pictures.ready.append(testing.allocator, .{ .name = image, .index = 0, .generation = 1, .width = 3, .height = 2, .pixels = &pixels });
    try testing.expect(pictures.draws(image) and !pictures.draws(.{ .url = "other.png" }));
    const size: Size = .{ .w = 30, .h = 40 };
    try expectEdges(&.{ down(10, 0, 20), down(30, 0, 20), down(0, 20, 40), down(10, 20, 40) }, &pictures, image, size, 0);
    try expectEdges(&.{ down(20, 0, 20), down(30, 0, 20), down(0, 20, 40), down(10, 20, 40) }, &pictures, image, size, 0.6);
    // Half of the picture over a clear image.
    const clear: paint.Image = .{ .linear = .{ .stops = &.{black(0, null)} } };
    const faded: paint.ComposedImage = .{ .cross_fade = &.{ .of(image, 0.5), .of(clear, 0.5) } };
    try expectEdges(&.{ down(20, 0, 20), down(30, 0, 20), down(0, 20, 40), down(10, 20, 40) }, &pictures, .{ .composed = &faded }, size, 0.4);
    const missing: paint.ComposedImage = .{ .fallback = .{ .image = .{ .url = "other.png" }, .color = .{black(255, null)} } };
    try expectEdges(&.{ down(0, 0, 40), down(30, 0, 40) }, &pictures, .{ .composed = &missing }, size, 0);
}

test "the columns of an image give the edges of its shape down" {
    const pixels = [_]u8{ 0, 0, 0, 0 } ++ [_]u8{ 9, 9, 9, 255 } ++ [_]u8{ 9, 9, 9, 255 } ++ [_]u8{ 0, 0, 0, 0 };
    var pictures: Pictures = .empty;
    defer pictures.deinit(testing.allocator);
    const image: paint.Image = .{ .url = "shape.png" };
    try pictures.ready.append(testing.allocator, .{ .name = image, .index = 0, .generation = 1, .width = 2, .height = 2, .pixels = &pixels });
    const size: Size = .{ .w = 20, .h = 40 };
    try expectEdgesAlong(.down, &.{ across(20, 0, 10), across(40, 0, 10), across(0, 10, 20), across(20, 10, 20) }, &pictures, image, size, 0);
    const hard: paint.Image = .{ .linear = .{ .angle = 180, .stops = &.{ black(0, .pixels(5)), black(255, .pixels(5)) } } };
    try expectEdgesAlong(.down, &.{ across(5, 0, 20), across(40, 0, 20) }, &.empty, hard, size, 0.9);
}
