//! Compares two pictures of the same size pixel by pixel, forgiving the
//! differences that two renderers' antialiasing makes and nothing else.
//!
//! A pixel differs when one of its channels is more than `Options.threshold`
//! away from the same channel in the other picture. Such a pixel is excused
//! as antialiasing for one of two reasons, each of which also asks for the
//! same colors in both pictures, so that a wrong color never is.
//!
//! - **Partly covered.** In one of the pictures its brightness lies strictly
//!   between the darkest and the brightest of its eight neighbors there, as
//!   the pixels along an antialiased edge do.
//! - **Placed a fraction of a pixel apart.** Two text stacks may place a
//!   glyph a fraction of a pixel apart, which moves a thin stem's ink from
//!   one column to the next. Across the five pixels of the row around it,
//!   both pictures hold the same ink in each channel, within an eighth, and
//!   its centroid is less than half a pixel from one picture to the other.
//!
//! An edge or a hairline that moved by a whole pixel leaves a pixel that is
//! fully covered in one picture and not at all in the other, which is no
//! partial coverage, and it moves the ink a whole pixel, so a shift of one
//! pixel always fails.
//!
//! Modelled on `expectEqualSlices` in std/testing.zig, which finds where two
//! slices differ and reports it, and on std/SemanticVersion.zig for a result
//! that formats itself with `{f}`.

const std = @import("std");

/// Four bytes a pixel, red, green, blue and alpha, row by row.
pub const Picture = struct {
    width: u32,
    height: u32,
    pixels: []const u8,

    fn at(picture: Picture, x: u32, y: u32) [4]u8 {
        const index = (@as(usize, y) * picture.width + x) * 4;
        return picture.pixels[index..][0..4].*;
    }
};

pub const Options = struct {
    /// The largest difference in one channel, out of 255, that still counts
    /// as the same color.
    threshold: u8 = 24,
};

pub const Result = struct {
    width: u32,
    height: u32,
    /// Pixels that differ and that no rule excuses. A test passes when there
    /// are none.
    differing: u32 = 0,
    /// Pixels that differ beyond the threshold but were excused as
    /// antialiasing.
    excused: u32 = 0,
    /// The largest difference in one channel over every pixel, out of 255.
    largest: u8 = 0,
    /// The largest difference among the pixels counted in `differing`.
    largest_differing: u8 = 0,
    /// The first differing pixel in reading order.
    first: ?[2]u32 = null,

    pub fn isPass(result: Result) bool {
        return result.differing == 0;
    }

    pub fn format(result: Result, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d} of {d} pixels differ, {d} excused as antialiasing, largest difference {d}", .{
            result.differing,
            @as(u64, result.width) * result.height,
            result.excused,
            result.largest,
        });
        if (result.first) |first| {
            try w.print(" (first at {d},{d}, largest there {d})", .{ first[0], first[1], result.largest_differing });
        }
    }
};

/// What a pixel of the difference picture shows.
pub const Mark = enum {
    same,
    excused,
    differing,
};

/// Compares `actual` with `expected`, which must be the same size. When
/// `marks` is not null it must hold one entry for each pixel, and each gets
/// what the comparison found there.
pub fn compare(actual: Picture, expected: Picture, options: Options, marks: ?[]Mark) Result {
    std.debug.assert(actual.width == expected.width);
    std.debug.assert(actual.height == expected.height);
    var result: Result = .{ .width = actual.width, .height = actual.height };
    var y: u32 = 0;
    while (y < actual.height) : (y += 1) {
        var x: u32 = 0;
        while (x < actual.width) : (x += 1) {
            const largest = difference(actual.at(x, y), expected.at(x, y));
            result.largest = @max(result.largest, largest);
            const mark: Mark = if (largest <= options.threshold)
                .same
            else if (isAntialiased(actual, expected, x, y, options) or
                isAntialiased(expected, actual, x, y, options) or
                isPlacedApart(actual, expected, x, y, options))
                .excused
            else
                .differing;
            switch (mark) {
                .same => {},
                .excused => result.excused += 1,
                .differing => {
                    result.differing += 1;
                    result.largest_differing = @max(result.largest_differing, largest);
                    if (result.first == null) result.first = .{ x, y };
                },
            }
            if (marks) |all| all[@as(usize, y) * actual.width + x] = mark;
        }
    }
    return result;
}

/// The largest difference between two pixels in one channel.
fn difference(a: [4]u8, b: [4]u8) u8 {
    var largest: u8 = 0;
    for (a, b) |left, right| largest = @max(largest, @max(left, right) - @min(left, right));
    return largest;
}

/// Brightness as the eye weighs the three colors, in thousandths of 255.
fn brightness(pixel: [4]u8) u32 {
    return @as(u32, pixel[0]) * 299 + @as(u32, pixel[1]) * 587 + @as(u32, pixel[2]) * 114;
}

/// Whether the pixel at `x`, `y` is partly covered in `picture`, and the
/// same pixel of `other` lies within the colors around it there.
fn isAntialiased(picture: Picture, other: Picture, x: u32, y: u32, options: Options) bool {
    const center = picture.at(x, y);
    const center_brightness = brightness(center);
    var darkest: u32 = std.math.maxInt(u32);
    var brightest: u32 = 0;
    var low: [4]u8 = center;
    var high: [4]u8 = center;
    var neighbors: u32 = 0;
    var ny = y -| 1;
    while (ny <= @min(y + 1, picture.height - 1)) : (ny += 1) {
        var nx = x -| 1;
        while (nx <= @min(x + 1, picture.width - 1)) : (nx += 1) {
            if (nx == x and ny == y) continue;
            const neighbor = picture.at(nx, ny);
            neighbors += 1;
            darkest = @min(darkest, brightness(neighbor));
            brightest = @max(brightest, brightness(neighbor));
            for (&low, &high, neighbor) |*lo, *hi, channel| {
                lo.* = @min(lo.*, channel);
                hi.* = @max(hi.*, channel);
            }
        }
    }
    if (neighbors == 0) return false;
    if (center_brightness <= darkest or center_brightness >= brightest) return false;
    for (low, high, other.at(x, y)) |lo, hi, channel| {
        if (channel +| options.threshold < lo or channel -| options.threshold > hi) return false;
    }
    return true;
}

/// How far the ink of a row may move, in pixels, and still be one glyph
/// placed a fraction of a pixel apart.
const largest_move = 0.5;

/// Whether the five pixels of the row around `x`, `y` hold the same ink in
/// both pictures, channel by channel, with centroids less than half a pixel
/// apart. Ink is how far a pixel is below the brightest of those pixels in
/// either picture, and the same ink in each channel is the same color.
fn isPlacedApart(a: Picture, b: Picture, x: u32, y: u32, options: Options) bool {
    const first = x -| 2;
    const last = @min(x + 2, a.width - 1);
    var brightest: [4]u8 = @splat(0);
    var i = first;
    while (i <= last) : (i += 1) {
        for (&brightest, a.at(i, y), b.at(i, y)) |*top, left, right| top.* = @max(top.*, left, right);
    }

    // For each picture, the ink of each channel and the ink of all three
    // weighted by distance from `first`.
    var ink: [2][3]f32 = @splat(@splat(0));
    var moment: [2]f32 = .{ 0, 0 };
    i = first;
    while (i <= last) : (i += 1) {
        const offset: f32 = @floatFromInt(i - first);
        for ([2]Picture{ a, b }, &ink, &moment) |picture, *channels, *weighted| {
            const pixel = picture.at(i, y);
            for (channels, brightest[0..3], pixel[0..3]) |*total, top, channel| {
                const here: f32 = @floatFromInt(top - channel);
                total.* += here;
                weighted.* += here * offset;
            }
        }
    }
    // Two rasterizers cover the same outline with somewhat more or less ink,
    // so the tolerance grows with the ink. An edge that moved a whole pixel
    // changes it by a third or more.
    const least: f32 = @floatFromInt(@as(u32, options.threshold) * 2);
    for (ink[0], ink[1]) |left, right| {
        if (@abs(left - right) > @max(least, @max(left, right) / 8)) return false;
    }
    const totals: [2]f32 = .{ ink[0][0] + ink[0][1] + ink[0][2], ink[1][0] + ink[1][1] + ink[1][2] };
    if (totals[0] == 0 or totals[1] == 0) return false;
    return @abs(moment[0] / totals[0] - moment[1] / totals[1]) < largest_move;
}

const testing = std.testing;

/// A picture of `width` by `height` white pixels with the columns from
/// `left` to `right` filled with `color` in every row, and a column on each
/// side of it at `edge` coverage.
fn bar(buffer: []u8, width: u32, height: u32, left: u32, right: u32, color: [4]u8, edge: u8) Picture {
    for (0..height) |y| {
        for (0..width) |x| {
            const pixel = buffer[(y * width + x) * 4 ..][0..4];
            const coverage: u32 = if (x >= left and x < right) 255 else if (x + 1 == left or x == right) edge else 0;
            for (pixel[0..3], color[0..3]) |*channel, ink| {
                channel.* = @intCast((@as(u32, ink) * coverage + 255 * (255 - coverage)) / 255);
            }
            pixel[3] = 255;
        }
    }
    return .{ .width = width, .height = height, .pixels = buffer[0 .. width * height * 4] };
}

const blue: [4]u8 = .{ 0x3b, 0x82, 0xf6, 0xff };

test "equal pictures pass with no difference" {
    var a: [12 * 4 * 4]u8 = undefined;
    var b: [12 * 4 * 4]u8 = undefined;
    const result = compare(bar(&a, 12, 4, 3, 8, blue, 0), bar(&b, 12, 4, 3, 8, blue, 0), .{}, null);
    try testing.expect(result.isPass());
    try testing.expectEqual(0, result.largest);
}

test "an edge moved by one pixel fails in every row" {
    var a: [12 * 4 * 4]u8 = undefined;
    var b: [12 * 4 * 4]u8 = undefined;
    var marks: [12 * 4]Mark = undefined;
    const result = compare(bar(&a, 12, 4, 3, 8, blue, 0), bar(&b, 12, 4, 4, 8, blue, 0), .{}, &marks);
    try testing.expect(!result.isPass());
    try testing.expectEqual(4, result.differing);
    try testing.expectEqual([2]u32{ 3, 0 }, result.first.?);
    try testing.expectEqual(Mark.differing, marks[12 + 3]);
    try testing.expectEqual(Mark.same, marks[12 + 4]);
}

test "an edge antialiased differently by two renderers is excused" {
    var a: [12 * 4 * 4]u8 = undefined;
    var b: [12 * 4 * 4]u8 = undefined;
    const result = compare(bar(&a, 12, 4, 3, 8, blue, 200), bar(&b, 12, 4, 3, 8, blue, 60), .{}, null);
    try testing.expect(result.isPass());
    try testing.expectEqual(8, result.excused);
    try testing.expect(result.largest > 24);
}

test "a hairline moved by one pixel fails" {
    var a: [12 * 4 * 4]u8 = undefined;
    var b: [12 * 4 * 4]u8 = undefined;
    const black: [4]u8 = .{ 0, 0, 0, 0xff };
    const result = compare(bar(&a, 12, 4, 5, 6, black, 0), bar(&b, 12, 4, 6, 7, black, 0), .{}, null);
    try testing.expectEqual(2 * 4, result.differing);
}

test "a stem placed a fraction of a pixel apart is excused" {
    // The ink of one stem split 63 and 140 between two columns, and 111 and
    // 93, as two text stacks drew the same glyph.
    var a: [8 * 3 * 4]u8 = @splat(255);
    var b: [8 * 3 * 4]u8 = @splat(255);
    for (0..3) |y| {
        @memset(a[(y * 8 + 3) * 4 ..][0..3], 192);
        @memset(a[(y * 8 + 4) * 4 ..][0..3], 115);
        @memset(b[(y * 8 + 3) * 4 ..][0..3], 144);
        @memset(b[(y * 8 + 4) * 4 ..][0..3], 162);
    }
    const result = compare(.{ .width = 8, .height = 3, .pixels = &a }, .{ .width = 8, .height = 3, .pixels = &b }, .{}, null);
    try testing.expect(result.isPass());
    try testing.expectEqual(6, result.excused);
}

test "a wrong color fails even inside an antialiased edge" {
    var a: [12 * 4 * 4]u8 = undefined;
    var b: [12 * 4 * 4]u8 = undefined;
    const red: [4]u8 = .{ 0xef, 0x44, 0x44, 0xff };
    const result = compare(bar(&a, 12, 4, 3, 8, blue, 128), bar(&b, 12, 4, 3, 8, red, 128), .{}, null);
    try testing.expectEqual(4 * 7, result.differing);
}

test "a small difference in color is within the threshold" {
    var a: [12 * 4 * 4]u8 = undefined;
    var b: [12 * 4 * 4]u8 = undefined;
    const near: [4]u8 = .{ 0x3b + 20, 0x82, 0xf6, 0xff };
    const result = compare(bar(&a, 12, 4, 3, 8, blue, 0), bar(&b, 12, 4, 3, 8, near, 0), .{}, null);
    try testing.expect(result.isPass());
    try testing.expectEqual(0, result.excused);
    try testing.expectEqual(20, result.largest);
}

test "the result reads as a sentence" {
    const result: Result = .{ .width = 4, .height = 2, .differing = 1, .excused = 2, .largest = 90, .largest_differing = 90, .first = .{ 3, 1 } };
    var buffer: [128]u8 = undefined;
    const line = try std.mem.print(&buffer, "{f}", .{result});
    try testing.expectEqualStrings("1 of 8 pixels differ, 2 excused as antialiasing, largest difference 90 (first at 3,1, largest there 90)", line);
}
