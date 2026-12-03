//! A window's rectangle with its corners rounded, as the rectangles whose
//! union a `wl_region` holds. A region takes no curve, so each corner is a
//! staircase: a band one logical pixel tall for each row of the corner,
//! as wide as the curve is at the middle of that row, with the rows of the
//! same width joined into one rectangle, and one rectangle between the
//! corners. That is as near to the curve as a protocol that takes a region
//! comes.
//!
//! An iterator that `next` moves on and that ends with null, as
//! `std.mem.WindowIterator` (std/mem.zig) is, so that building a region
//! takes no memory of zui's.

const Region = @This();

const std = @import("std");

const protocols = @import("wayland_protocols");
const wl = protocols.client.wl;

width: u31,
height: u31,
/// The radius in whole logical pixels, at most half the shorter side.
radius: u31,
/// The next row to give, counted over the top corners' rows, the middle,
/// and the bottom corners' rows.
row: u32 = 0,

/// A rectangle in the surface's coordinates, as `wl_region.add` takes it.
pub const Rect = struct {
    x: i32,
    y: i32,
    w: i32,
    h: i32,
};

/// The region of a window `width` by `height` logical pixels whose corners
/// have the radius `radius`, which is rounded and cut to half the shorter
/// side.
pub fn init(width: u31, height: u31, radius: f32) Region {
    const most = @min(width, height) / 2;
    const whole: u31 = if (radius > 0) std.math.lossyCast(u31, @round(radius)) else 0;
    return .{ .width = width, .height = height, .radius = @min(whole, most) };
}

/// The next rectangle, or null after the last.
pub fn next(region: *Region) ?Rect {
    const r = region.radius;
    while (region.row <= 2 * @as(u32, r)) {
        if (region.row < r) {
            // A top corner's rows, down from the edge.
            const first = region.row;
            const inset = region.insetAt(first);
            while (region.row < r and region.insetAt(region.row) == inset) region.row += 1;
            return region.band(first, region.row - first, inset);
        }
        if (region.row == r) {
            region.row += 1;
            const middle = region.height - 2 * r;
            if (middle == 0) continue;
            return .{ .x = 0, .y = r, .w = region.width, .h = middle };
        }
        // A bottom corner's rows, down from the middle, which mirror the
        // top corner's rows up from it.
        const first = region.row - r - 1;
        const inset = region.insetAt(r - 1 - first);
        while (region.row <= 2 * @as(u32, r) and region.insetAt(r - 1 - (region.row - r - 1)) == inset) region.row += 1;
        const rows = region.row - r - 1 - first;
        return region.band(region.height - r + first, rows, inset);
    }
    return null;
}

/// A band of `rows` rows from `y`, cut by `inset` at each side.
fn band(region: *const Region, y: u32, rows: u32, inset: u31) Rect {
    return .{ .x = inset, .y = @intCast(y), .w = region.width - 2 * inset, .h = @intCast(rows) };
}

/// How far in from each side the curve of a top corner is at the middle of
/// row `row`, which counts down from the top edge.
fn insetAt(region: *const Region, row: u32) u31 {
    const r: f32 = @floatFromInt(region.radius);
    const above_center = r - (@as(f32, @floatFromInt(row)) + 0.5);
    return @round(r - @sqrt(r * r - above_center * above_center));
}

/// Makes a `wl_region` of `region` on `compositor`. The caller destroys it,
/// which a request that takes a region allows at once, since it copies it.
pub fn create(region: Region, compositor: *wl.Compositor) error{OutOfMemory}!*wl.Region {
    const made = try compositor.createRegion();
    var rects = region;
    while (rects.next()) |rect| made.add(rect.x, rect.y, rect.w, rect.h);
    return made;
}

const testing = std.testing;

/// How many logical pixels the rectangles of `region` cover, and fails when
/// two of them overlap, one leaves the window, or the union is not the same
/// at the bottom as at the top and on the right as on the left.
fn expectCovered(region: Region) !u32 {
    var cover: [64][64]bool = @splat(@splat(false));
    var rects = region;
    var count: u32 = 0;
    while (rects.next()) |rect| {
        try testing.expect(rect.x >= 0 and rect.y >= 0 and rect.w > 0 and rect.h > 0);
        try testing.expect(rect.x + rect.w <= region.width and rect.y + rect.h <= region.height);
        for (@intCast(rect.y)..@intCast(rect.y + rect.h)) |y| {
            for (@intCast(rect.x)..@intCast(rect.x + rect.w)) |x| {
                try testing.expect(!cover[y][x]);
                cover[y][x] = true;
                count += 1;
            }
        }
    }
    for (0..region.height) |y| {
        for (0..region.width) |x| {
            try testing.expectEqual(cover[y][x], cover[region.height - 1 - y][x]);
            try testing.expectEqual(cover[y][x], cover[y][region.width - 1 - x]);
        }
    }
    return count;
}

test "a region with square corners is one rectangle over the window" {
    var region: Region = .init(40, 30, 0);
    try testing.expectEqual(Rect{ .x = 0, .y = 0, .w = 40, .h = 30 }, region.next().?);
    try testing.expectEqual(null, region.next());
    try testing.expectEqual(1200, try expectCovered(.init(40, 30, -3)));
}

test "rounded corners leave out what lies outside the curve, and as many pixels as a circle's corners do" {
    const region: Region = .init(60, 40, 14);
    const covered = try expectCovered(region);
    // A circle of radius 14 leaves out (4 - pi) * 14 * 14, about 168
    // pixels, at its four corners.
    const left_out: f32 = @floatFromInt(60 * 40 - covered);
    try testing.expectApproxEqAbs((4 - std.math.pi) * 14 * 14, left_out, 12);

    var rects = region;
    // The top row is the narrowest, cut where the curve meets its middle.
    const top = rects.next().?;
    try testing.expectEqual(0, top.y);
    try testing.expectEqual(region.insetAt(0), top.x);
    try testing.expect(top.x > 0 and top.x < 14);
    // Rows of one width are one rectangle, so there are fewer of them than
    // rows of the corners.
    var count: u32 = 1;
    while (rects.next()) |_| count += 1;
    try testing.expect(count < 2 * 14 + 1);
}

test "a radius past half the shorter side is cut to it, and leaves no middle" {
    const region: Region = .init(20, 10, 40);
    try testing.expectEqual(5, region.radius);
    _ = try expectCovered(region);
    var rects = region;
    while (rects.next()) |rect| try testing.expect(rect.h <= 5);
}
