//! How web-platform-tests compares the picture of a test with the picture
//! of its reference: pixel by pixel on red, green and blue, counting the
//! pixels that differ and the largest difference in one channel, and how a
//! page's `<meta name="fuzzy">` lets the two differ by a range of each.
//!
//! The rules are those of wptrunner, which the results of web-platform-tests
//! come from: `get_differences` and `check_pass` of
//! `tools/wptrunner/wptrunner/executors/base.py`, and the parsing of the
//! meta element in `tools/manifest/sourcefile.py`. Two pictures with no
//! fuzziness match only when no pixel differs. With fuzziness they match
//! when no pixel differs and the range of pixels starts at zero, or no
//! channel differs and the range of differences starts at zero, or both
//! counts lie in their ranges, ends included.
//!
//! Modelled on `compare.zig` of the reference harness, which takes the same
//! `Picture`, and on std/SemanticVersion.zig for a value that parses from
//! text and formats itself with `{f}`.

const std = @import("std");
const Picture = @import("compare").Picture;

/// How two pictures of the same size differ.
pub const Difference = struct {
    /// The largest difference in one channel of one pixel, out of 255.
    max_difference: u8 = 0,
    /// How many pixels differ in some channel.
    total_pixels: u32 = 0,

    pub fn isNone(difference: Difference) bool {
        return difference.total_pixels == 0;
    }

    pub fn format(difference: Difference, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("{d} pixels differ, by {d} at most", .{ difference.total_pixels, difference.max_difference });
    }
};

/// Measures how `a` and `b`, of the same size, differ on red, green and
/// blue. Alpha is left out, as wptrunner converts both pictures to RGB.
pub fn measure(a: Picture, b: Picture) Difference {
    std.debug.assert(a.width == b.width);
    std.debug.assert(a.height == b.height);
    var difference: Difference = .{};
    const count = @as(usize, a.width) * a.height;
    for (0..count) |i| {
        const left = a.pixels[i * 4 ..][0..3];
        const right = b.pixels[i * 4 ..][0..3];
        var largest: u8 = 0;
        for (left, right) |x, y| largest = @max(largest, @max(x, y) - @min(x, y));
        if (largest == 0) continue;
        difference.total_pixels += 1;
        difference.max_difference = @max(difference.max_difference, largest);
    }
    return difference;
}

/// Both ends included.
pub const Range = struct {
    min: u32,
    max: u32,

    fn holds(range: Range, value: u32) bool {
        return range.min <= value and value <= range.max;
    }
};

/// The difference a test allows against one of its references, or against
/// all of them.
pub const Fuzzy = struct {
    max_difference: Range,
    total_pixels: Range,
    /// The reference the value names before a `:`, as the page wrote it, or
    /// null for every reference. It points into the text it was parsed from.
    reference: ?[]const u8 = null,

    pub const ParseError = error{InvalidFuzzy};

    /// Parses the `content` of a `<meta name="fuzzy">`: two ranges split by
    /// `;`, each `N` or `N-M`, named `maxDifference=` and `totalPixels=` or
    /// in that order, after an optional reference and a `:`.
    pub fn parse(content: []const u8) ParseError!Fuzzy {
        var text = content;
        var reference: ?[]const u8 = null;
        if (std.mem.findScalarLast(u8, text, ':')) |colon| {
            reference = std.mem.trim(u8, text[0..colon], " \t\n");
            text = text[colon + 1 ..];
        }
        var parts = std.mem.splitScalar(u8, text, ';');
        var named: [2]?Range = .{ null, null };
        var positional: [2]Range = undefined;
        var positional_len: usize = 0;
        var count: usize = 0;
        while (parts.next()) |part| : (count += 1) {
            if (count == 2) return error.InvalidFuzzy;
            var value = std.mem.trim(u8, part, " \t\n");
            if (std.mem.findScalar(u8, value, '=')) |equals| {
                const name = std.mem.trim(u8, value[0..equals], " \t\n");
                value = std.mem.trim(u8, value[equals + 1 ..], " \t\n");
                const slot: usize = if (std.mem.eql(u8, name, "maxDifference")) 0 else if (std.mem.eql(u8, name, "totalPixels")) 1 else return error.InvalidFuzzy;
                if (named[slot] != null) return error.InvalidFuzzy;
                named[slot] = try parseRange(value);
            } else {
                positional[positional_len] = try parseRange(value);
                positional_len += 1;
            }
        }
        if (count != 2) return error.InvalidFuzzy;
        var next_positional: usize = 0;
        var ranges: [2]Range = undefined;
        for (&ranges, named) |*range, given| {
            range.* = given orelse taken: {
                if (next_positional == positional_len) return error.InvalidFuzzy;
                next_positional += 1;
                break :taken positional[next_positional - 1];
            };
        }
        return .{ .max_difference = ranges[0], .total_pixels = ranges[1], .reference = reference };
    }

    fn parseRange(text: []const u8) ParseError!Range {
        if (std.mem.findScalar(u8, text, '-')) |dash| {
            return .{
                .min = std.fmt.parseInt(u32, std.mem.trim(u8, text[0..dash], " "), 10) catch return error.InvalidFuzzy,
                .max = std.fmt.parseInt(u32, std.mem.trim(u8, text[dash + 1 ..], " "), 10) catch return error.InvalidFuzzy,
            };
        }
        const value = std.fmt.parseInt(u32, text, 10) catch return error.InvalidFuzzy;
        return .{ .min = value, .max = value };
    }

    pub fn format(fuzzy: Fuzzy, w: *std.Io.Writer) std.Io.Writer.Error!void {
        try w.print("maxDifference={d}-{d};totalPixels={d}-{d}", .{ fuzzy.max_difference.min, fuzzy.max_difference.max, fuzzy.total_pixels.min, fuzzy.total_pixels.max });
    }
};

/// Whether two pictures that differ by `difference` count as equal under
/// `fuzzy`, as `check_pass` decides it.
pub fn isEqual(difference: Difference, fuzzy: ?Fuzzy) bool {
    const allowed = fuzzy orelse return difference.total_pixels == 0;
    if (allowed.max_difference.min == 0 and allowed.max_difference.max == 0 and allowed.total_pixels.min == 0 and allowed.total_pixels.max == 0) {
        return difference.total_pixels == 0;
    }
    return (difference.total_pixels == 0 and allowed.total_pixels.min == 0) or
        (difference.max_difference == 0 and allowed.max_difference.min == 0) or
        (allowed.max_difference.holds(difference.max_difference) and allowed.total_pixels.holds(difference.total_pixels));
}

const testing = std.testing;

test "the two counts of a difference" {
    var a: [3 * 4]u8 = @splat(255);
    var b: [3 * 4]u8 = @splat(255);
    b[0] = 250;
    b[4 + 2] = 200;
    b[8 + 3] = 0;
    const difference = measure(.{ .width = 3, .height = 1, .pixels = &a }, .{ .width = 3, .height = 1, .pixels = &b });
    try testing.expectEqual(2, difference.total_pixels);
    try testing.expectEqual(55, difference.max_difference);
}

test "fuzziness parses named, positional, ranged and keyed" {
    const named = try Fuzzy.parse("maxDifference=15;totalPixels=300");
    try testing.expectEqual(Range{ .min = 15, .max = 15 }, named.max_difference);
    try testing.expectEqual(Range{ .min = 300, .max = 300 }, named.total_pixels);
    const positional = try Fuzzy.parse("10-15;200-300");
    try testing.expectEqual(Range{ .min = 200, .max = 300 }, positional.total_pixels);
    const swapped = try Fuzzy.parse("totalPixels=0-5; maxDifference=0-2");
    try testing.expectEqual(Range{ .min = 0, .max = 2 }, swapped.max_difference);
    const keyed = try Fuzzy.parse("ref.html:0-1;0-10");
    try testing.expectEqualStrings("ref.html", keyed.reference.?);
    try testing.expectError(error.InvalidFuzzy, Fuzzy.parse("15"));
    try testing.expectError(error.InvalidFuzzy, Fuzzy.parse("a=1;b=2"));
}

test "equality under fuzziness follows check_pass" {
    try testing.expect(isEqual(.{}, null));
    try testing.expect(!isEqual(.{ .max_difference = 1, .total_pixels = 1 }, null));
    const allowed = try Fuzzy.parse("1-3;10-20");
    try testing.expect(isEqual(.{ .max_difference = 2, .total_pixels = 15 }, allowed));
    try testing.expect(!isEqual(.{ .max_difference = 4, .total_pixels = 15 }, allowed));
    try testing.expect(!isEqual(.{ .max_difference = 2, .total_pixels = 21 }, allowed));
    // A range that starts above zero still lets identical pictures through
    // only when the other range starts at zero.
    try testing.expect(!isEqual(.{}, allowed));
    try testing.expect(isEqual(.{}, try Fuzzy.parse("0-3;10-20")));
}
