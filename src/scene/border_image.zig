//! The records of a border image, css-backgrounds-3 §border-images: the
//! image cut by four lines into nine slices, the corners scaled into the
//! corners of the border image area, the sides scaled and tiled along its
//! sides, and the middle over what the sides hold when the image fills. A
//! border of the mask, css-masking-1 §the-mask-border, draws the same.
//!
//! Each tile is the whole image placed so that its slice lands on the
//! tile, and cut to the tile, so a picture and a gradient both draw
//! through `layers.Prepared`. A gradient's own size is the border image
//! area's, and a tile stretches it as it would a picture, a conic
//! gradient's angles with it.
//!
//! The image ignores the border's corner radii, as css-backgrounds-3
//! §border-image says.
//!
//! A namespace of functions over the records list of a segment, as
//! `layers.zig` is, and as std/mem.zig is a namespace of functions over
//! slices.

const std = @import("std");
const Allocator = std.mem.Allocator;
const geometry = @import("../geometry.zig");
const scene = @import("../scene.zig");
const style = @import("../style.zig");
const layers = @import("layers.zig");
const Rect = geometry.Rect;
const Record = scene.Record;
const BorderImage = style.BorderImage;

/// The most tiles along one side.
pub const max_tiles = 64;

/// The border image area of an element whose border box is `rect` and
/// whose border is `widths` wide: the border box, out by the outset
/// (css-backgrounds-3 §border-image-outset).
pub fn areaOf(border: BorderImage, rect: Rect, widths: geometry.Edges) Rect {
    const by = sidesOf(border.outset, widths, .{ .w = rect.w, .h = rect.h }, null);
    return .{ .x = rect.x - by[3], .y = rect.y - by[0], .w = rect.w + by[1] + by[3], .h = rect.h + by[0] + by[2] };
}

/// Whether the image draws, so that it takes the place of the border's
/// styles: a gradient always, and a picture once it is ready, as
/// css-backgrounds-3 §border-image-source falls back to the styles.
pub fn isReady(pictures: layers.Pictures, border: BorderImage) bool {
    return switch (layers.pictureOf(pictures, border.source)) {
        .missing => false,
        .gradient => border.source != .none,
        .picture => true,
    };
}

/// Appends the records of `border` for an element of `boxes`, whose border
/// widths it scales by, and returns a rectangle that holds them, or null
/// when they draw nothing.
pub fn append(gpa: Allocator, records: *std.ArrayList(Record), pictures: layers.Pictures, boxes: layers.Boxes, border: BorderImage) Allocator.Error!?Rect {
    if (border.source == .none) return null;
    const found = layers.pictureOf(pictures, border.source);
    if (found == .missing) return null;
    const area = areaOf(border, boxes.border, boxes.widths);
    if (!(area.w > 0 and area.h > 0)) return null;
    const image = found.size() orelse geometry.Size{ .w = area.w, .h = area.h };
    const slices = slicesOf(border.slice, image);
    var widths = sidesOf(border.width, boxes.widths, .{ .w = area.w, .h = area.h }, slices);
    // css-backgrounds-3 §border-image-width: widths whose opposite sides
    // overlap all shrink by the same factor.
    const factor = @min(@min(1, area.h / @max(widths[0] + widths[2], 1e-6)), area.w / @max(widths[1] + widths[3], 1e-6));
    for (&widths) |*width| width.* *= factor;

    const x: [4]f32 = .{ area.x, area.x + widths[3], area.x + area.w - widths[1], area.x + area.w };
    const y: [4]f32 = .{ area.y, area.y + widths[0], area.y + area.h - widths[2], area.y + area.h };
    const sx: [4]f32 = .{ 0, slices[3], image.w - slices[1], image.w };
    const sy: [4]f32 = .{ 0, slices[0], image.h - slices[2], image.h };
    // How much each side's slice scales across the side: the top's and
    // the bottom's by their heights, the left's and the right's by their
    // widths. The middle takes the top's, or the bottom's when the top's
    // is none, and the left's, or the right's.
    const top = ratio(widths[0], slices[0]);
    const bottom = ratio(widths[2], slices[2]);
    const left = ratio(widths[3], slices[3]);
    const right = ratio(widths[1], slices[1]);
    const across_middle = top orelse bottom;
    const down_middle = left orelse right;

    var drawn: ?Rect = null;
    for (0..3) |row| {
        for (0..3) |column| {
            if (row == 1 and column == 1 and !border.fill) continue;
            const region: Rect = .{ .x = x[column], .y = y[row], .w = x[column + 1] - x[column], .h = y[row + 1] - y[row] };
            const slice: Rect = .{ .x = sx[column], .y = sy[row], .w = sx[column + 1] - sx[column], .h = sy[row + 1] - sy[row] };
            if (!(region.w > 0 and region.h > 0 and slice.w > 0 and slice.h > 0)) continue;
            // A corner stretches its slice to fit. A side stretches across
            // and tiles along, each tile its slice scaled by how much the
            // side scales across.
            const tile_w = if (column != 1) region.w else switch (row) {
                0 => scaled(slice.w, top),
                2 => scaled(slice.w, bottom),
                else => scaled(slice.w, across_middle),
            } orelse region.w;
            const tile_h = if (row != 1) region.h else switch (column) {
                0 => scaled(slice.h, left),
                2 => scaled(slice.h, right),
                else => scaled(slice.h, down_middle),
            } orelse region.h;
            const across = if (column == 1) tilesAlong(border.repeat_x, region.x, region.w, tile_w) else Tiles.one(region.x, region.w);
            const down = if (row == 1) tilesAlong(border.repeat_y, region.y, region.h, tile_h) else Tiles.one(region.y, region.h);
            if (across.count == 0 or down.count == 0) continue;
            // The whole image as each tile places it.
            const placed: geometry.Size = .{ .w = image.w * across.size / slice.w, .h = image.h * down.size / slice.h };
            var prepared: layers.Prepared = undefined;
            if (!try prepared.init(gpa, records, pictures, border.source, found, placed, image, @as(usize, across.count) * down.count)) return drawn;
            for (0..down.count) |tile_row| {
                for (0..across.count) |tile_column| {
                    const tile: Rect = .{
                        .x = across.first + @as(f32, @floatFromInt(tile_column)) * across.step,
                        .y = down.first + @as(f32, @floatFromInt(tile_row)) * down.step,
                        .w = across.size,
                        .h = down.size,
                    };
                    const painted = intersect(tile, region) orelse continue;
                    const rect: Rect = .{
                        .x = tile.x - slice.x * across.size / slice.w,
                        .y = tile.y - slice.y * down.size / slice.h,
                        .w = placed.w,
                        .h = placed.h,
                    };
                    if (try prepared.appendTile(gpa, records, rect, painted, .{})) |shown| {
                        drawn = if (drawn) |inside| hull(inside, shown) else shown;
                    }
                }
            }
        }
    }
    return drawn;
}

/// How far each line is from its side of an image `image` large, top,
/// right, bottom and left, clamped to the image, as
/// css-backgrounds-3 §border-image-slice clamps them.
fn slicesOf(slice: [4]style.Distance, image: geometry.Size) [4]f32 {
    return .{
        std.math.clamp(slice[0].resolve(image.h), 0, image.h),
        std.math.clamp(slice[1].resolve(image.w), 0, image.w),
        std.math.clamp(slice[2].resolve(image.h), 0, image.h),
        std.math.clamp(slice[3].resolve(image.w), 0, image.w),
    };
}

/// The widths of the four sides of `sides` against a border `widths` wide
/// and an area `area` large, where `auto` takes the slice's width from
/// `slices`, or 0 where there are none, as for an outset.
fn sidesOf(sides: [4]style.paint.ImageWidth, widths: geometry.Edges, area: geometry.Size, slices: ?[4]f32) [4]f32 {
    const borders: [4]f32 = .{ widths.top, widths.right, widths.bottom, widths.left };
    const bases: [4]f32 = .{ area.h, area.w, area.h, area.w };
    var result: [4]f32 = undefined;
    for (&result, sides, borders, bases, 0..) |*out, side, border, basis, i| {
        out.* = @max(0, switch (side) {
            .times => |times| times * border,
            .length => |d| d.resolve(basis),
            .auto => if (slices) |cut| cut[i] else 0,
        });
    }
    return result;
}

/// How much a slice `slice` long scales to `width`, or null when the slice
/// has no length or the width is none, which scales nothing.
fn ratio(width: f32, slice: f32) ?f32 {
    if (!(slice > 0) or !(width > 0)) return null;
    return width / slice;
}

fn scaled(length: f32, by: ?f32) ?f32 {
    return if (by) |factor| length * factor else null;
}

/// Where the tiles of a side are along one axis: the first, the step to
/// the next, each one's length, and how many.
const Tiles = struct {
    first: f32,
    step: f32,
    size: f32,
    count: u32,

    /// One tile that fills the side.
    fn one(start: f32, length: f32) Tiles {
        return .{ .first = start, .step = length, .size = length, .count = 1 };
    }
};

/// The tiles along a side from `start` of `length`, each `tile` long
/// before `repeat` scales it, as css-backgrounds-3 §border-image-repeat
/// places them.
fn tilesAlong(repeat: style.paint.ImageRepeat, start: f32, length: f32, tile: f32) Tiles {
    if (!(tile > 0)) return .one(start, length);
    switch (repeat) {
        .stretch => return .one(start, length),
        .repeat => {
            // The middle tile is centered on the side.
            const half = @ceil((length / tile - 1) / 2);
            const count = std.math.clamp(2 * half + 1, 1, max_tiles);
            const first = start + length / 2 - tile / 2 - @floor(count / 2) * tile;
            return .{ .first = first, .step = tile, .size = tile, .count = @trunc(count) };
        },
        .round => {
            const count = std.math.clamp(@round(length / tile), 1, max_tiles);
            const size = length / count;
            return .{ .first = start, .step = size, .size = size, .count = @trunc(count) };
        },
        .space => {
            const count = @min(@floor(length / tile), max_tiles);
            if (count < 1) return .{ .first = start, .step = tile, .size = tile, .count = 0 };
            const gap = (length - count * tile) / (count + 1);
            return .{ .first = start + gap, .step = tile + gap, .size = tile, .count = @trunc(count) };
        },
    }
}

fn intersect(a: Rect, b: Rect) ?Rect {
    const x = @max(a.x, b.x);
    const y = @max(a.y, b.y);
    const right = @min(a.x + a.w, b.x + b.w);
    const bottom = @min(a.y + a.h, b.y + b.h);
    if (!(right > x and bottom > y)) return null;
    return .{ .x = x, .y = y, .w = right - x, .h = bottom - y };
}

fn hull(a: Rect, b: Rect) Rect {
    const x = @min(a.x, b.x);
    const y = @min(a.y, b.y);
    return .{ .x = x, .y = y, .w = @max(a.x + a.w, b.x + b.w) - x, .h = @max(a.y + a.h, b.y + b.h) - y };
}

test "a side repeats from a tile centered on it, and rounds to whole tiles that fill it" {
    const centered = tilesAlong(.repeat, 0, 100, 30);
    try std.testing.expectEqual(5, centered.count);
    try std.testing.expectApproxEqAbs(35, centered.first + 2 * centered.step, 1e-4);
    const round = tilesAlong(.round, 10, 100, 30);
    try std.testing.expectEqual(3, round.count);
    try std.testing.expectApproxEqAbs(100.0 / 3.0, round.size, 1e-4);
    const space = tilesAlong(.space, 0, 100, 30);
    try std.testing.expectEqual(3, space.count);
    try std.testing.expectApproxEqAbs(2.5, space.first, 1e-4);
}

test "widths whose opposite sides overlap shrink alike, and an outset grows the area" {
    const image: BorderImage = .{ .source = .none, .outset = @splat(.{ .length = .pixels(4) }) };
    const area = areaOf(image, .{ .x = 10, .y = 10, .w = 50, .h = 30 }, .all(2));
    try std.testing.expectEqual(Rect{ .x = 6, .y = 6, .w = 58, .h = 38 }, area);
    const sides = sidesOf(@splat(.{ .times = 3 }), .{ .top = 1, .right = 2, .bottom = 1, .left = 2 }, .{ .w = 100, .h = 100 }, null);
    try std.testing.expectEqual([4]f32{ 3, 6, 3, 6 }, sides);
}

test "a conic gradient in a slice turns with it, by how much more the slice stretches down than across" {
    // A box of 120 by 80 with borders 10 wide, its image sliced at 20: a
    // corner scales by a half each way, the top by 1.25 across and a half
    // down, the left by a half across and 1.5 down, and the middle by 1.25
    // across and 1.5 down.
    const gpa = std.testing.allocator;
    var target: scene.Scene = .{};
    var records: std.ArrayList(Record) = .empty;
    defer records.deinit(gpa);
    const stops = [_]style.Stop{ .{ .color = .rgb(0xff0000) }, .{ .color = .rgb(0x0000ff) } };
    const image: BorderImage = .{ .source = .{ .conic = .{ .stops = &stops } }, .slice = @splat(.pixels(20)), .fill = true };
    const boxes: layers.Boxes = .of(.{ .x = 0, .y = 0, .w = 120, .h = 80 }, .{}, .all(10), .all(10));
    _ = try append(gpa, &records, .{ .target = &target, .atlas = undefined }, boxes, image);

    // The first of each region's ramps, row by row.
    var stretches: [9]f32 = undefined;
    var count: usize = 0;
    var last: ?Rect = null;
    for (records.items) |record| {
        if (!record.isRamp()) continue;
        if (last != null and std.meta.eql(last.?, record.rect)) continue;
        last = record.rect;
        stretches[count] = record.stretchOf();
        count += 1;
    }
    try std.testing.expectEqual(9, count);
    const expected = [9]f32{ 1, 0.4, 1, 3, 1.2, 3, 1, 0.4, 1 };
    for (expected, stretches) |want, got| try std.testing.expectApproxEqRel(want, got, 1e-3);
}
