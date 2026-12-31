//! A text stack for tests, which needs no font. Each code point is one
//! glyph whose advance is half the font size, and "<=" is one glyph,
//! U+2264, as a programming font ligates it. A right-to-left run comes out
//! reversed with its brackets mirrored, a glyph rasterizes as a solid box,
//! and the stack counts the calls made to it.

const std = @import("std");
const Allocator = std.mem.Allocator;
const Icon = @import("../icon.zig").Icon;
const path = @import("../path.zig");
const scene = @import("../scene.zig");
const text = @import("../text.zig");
const Text = @This();

/// How many times `matchFont` ran.
match_calls: usize = 0,
/// How many times `shape` ran.
shape_calls: usize = 0,
/// How many times `rasterize` ran.
rasterize_calls: usize = 0,
/// How many times `rasterizeIcon` ran.
rasterize_icon_calls: usize = 0,
/// How many times `rasterizePath` ran.
rasterize_path_calls: usize = 0,
/// The share of the size by which each face raises its alphabetic baseline over
/// the zero of its glyphs, and whether that is any.
alphabetic: f32 = 0,
raises_alphabetic: bool = false,

pub const Options = struct {};

/// The first code point that rasterizes in color, as an emoji does.
pub const first_color_code_point = 0x1F000;

pub fn init(gpa: Allocator, io: std.Io, options: Options) error{}!Text {
    _ = gpa;
    _ = io;
    _ = options;
    return .{};
}

pub fn deinit(stack: *Text) void {
    stack.* = undefined;
}

/// Every request matches, and two requests that differ get different faces.
pub fn matchFont(stack: *Text, font: text.Font) error{}!text.FontId {
    stack.match_calls += 1;
    const family: u16 = @truncate(@backingInt(font.family));
    // The regular weight is 0, so that the default font is face 0.
    const weight: u16 = @backingInt(font.weight);
    return text.FontId.face(@fromBackingInt((family << 9) | (weight << 1) | @intFromBool(font.italic)));
}

/// The ascent is three quarters of the size and the descent is the rest, so
/// one line is as tall as the font size.
pub fn metrics(stack: *Text, font: text.FontId, px: f32) text.Metrics {
    _ = stack;
    _ = font;
    return .{ .ascent = px * 0.75, .descent = px * 0.25, .line_gap = 0 };
}

/// The x-height is half the size.
pub fn xHeight(stack: *Text, font: text.FontId, px: f32) f32 {
    _ = stack;
    _ = font;
    return px / 2;
}

/// The mathematical baseline is three tenths of the size, the hanging one six
/// tenths, and the square of an ideograph goes from an eighth under the zero to
/// seven eighths over it.
pub fn baselines(stack: *Text, font: text.FontId, px: f32) text.Baselines {
    _ = font;
    return .{
        .alphabetic = stack.alphabetic * px,
        .mathematical = 0.3 * px,
        .hanging = 0.6 * px,
        .ideographic = .{ -0.125 * px, 0.875 * px },
    };
}

/// One glyph for each code point, in visual order: left to right, or right
/// to left for a run in that direction, where each character with a
/// Bidi_Mirroring_Glyph is drawn as that glyph. The glyph is the code
/// point, and a byte that is not UTF-8 becomes the replacement character.
/// "<=" is one glyph, U+2264, whose cluster is that of "<".
pub fn shape(
    stack: *Text,
    gpa: Allocator,
    line: []const u8,
    font: text.FontId,
    px: f32,
    direction: text.Direction,
    out: *std.ArrayList(text.ShapedGlyph),
) Allocator.Error!void {
    return stack.shapeRun(.ligatures, gpa, line, font, px, direction, out);
}

/// `shape`, with the ligature of `<=` or without it.
fn shapeRun(
    stack: *Text,
    comptime forms: enum { ligatures, letters },
    gpa: Allocator,
    line: []const u8,
    font: text.FontId,
    px: f32,
    direction: text.Direction,
    out: *std.ArrayList(text.ShapedGlyph),
) Allocator.Error!void {
    stack.shape_calls += 1;
    const advance = px / 2;
    const first = out.items.len;
    var x: f32 = 0;
    var offset: usize = 0;
    while (offset < line.len) {
        if (forms == .ligatures and std.mem.startsWith(u8, line[offset..], "<=")) {
            try out.append(gpa, .{ .glyph = 0x2264, .font = font, .x = x, .y = 0, .advance = advance, .cluster = @intCast(offset) });
            x += advance;
            offset += 2;
            continue;
        }
        // Inlined by force: two forms of this loop call it, and LLVM then
        // calls it for each glyph.
        const decoded = @call(.always_inline, decode, .{line[offset..]});
        try out.append(gpa, .{
            .glyph = decoded.code_point,
            .font = font,
            .x = x,
            .y = 0,
            .advance = advance,
            .cluster = @intCast(offset),
            .drop = undefined,
        });
        x += advance;
        offset += decoded.len;
    }
    if (direction == .right_to_left) reverseRun(out.items[first..]);
}

/// `shape`, whatever the variant, with no ligature where letters are spaced.
/// An upright glyph is as high as the font size and stands in the middle of
/// its line, and a full stop has another glyph there, U+FE12.
pub fn shapeWith(
    stack: *Text,
    gpa: Allocator,
    line: []const u8,
    font: text.FontId,
    px: f32,
    direction: text.Direction,
    options: text.ShapeOptions,
    out: *std.ArrayList(text.ShapedGlyph),
) Allocator.Error!void {
    const first = out.items.len;
    if (options.is_letter_spaced) {
        try stack.shapeRun(.letters, gpa, line, font, px, direction, out);
    } else {
        try stack.shape(gpa, line, font, px, direction, out);
    }
    if (!options.is_upright) return;
    for (out.items[first..], 0..) |*glyph, index| {
        if (glyph.glyph == 0x3002) glyph.glyph = 0xfe12;
        glyph.* = .{
            .glyph = glyph.glyph,
            .font = font,
            .x = px * @as(f32, @floatFromInt(index)),
            // Its baseline is as far under the top of its room as the ascent.
            .drop = @floatCast(px * 0.75),
            .y = glyph.advance / 2,
            .advance = px,
            .cluster = glyph.cluster,
        };
    }
}

/// Puts the glyphs of a run that reads right to left in visual order, with
/// each mirrored where it has a Bidi_Mirroring_Glyph.
fn reverseRun(glyphs: []text.ShapedGlyph) void {
    std.mem.reverse(text.ShapedGlyph, glyphs);
    for (glyphs, 0..) |*glyph, index| {
        glyph.x = glyph.advance * @as(f32, @floatFromInt(index));
        glyph.glyph = text.bidi.mirror(@intCast(glyph.glyph)) orelse glyph.glyph;
    }
}

/// A solid box as wide as the advance and as tall as the ascent, standing on
/// the baseline, and turned or narrowed as the face says. White space is empty.
/// A code point from `first_color_code_point` up is `rgba8`, and every other is
/// `a8`.
pub inline fn rasterize(
    stack: *Text,
    gpa: Allocator,
    key: text.GlyphKey,
    out: *std.ArrayList(u8),
) Allocator.Error!text.GlyphImage {
    stack.rasterize_calls += 1;
    if (key.font.turn() != .none) return rasterizeTurned(gpa, key, out);
    return rasterizeLevel(gpa, key.glyph, key.size, out);
}

/// `rasterize` for a glyph of a horizontal line. It takes the two fields of
/// the key apart, which reach it in registers.
noinline fn rasterizeLevel(gpa: Allocator, glyph: u32, size: u32, out: *std.ArrayList(u8)) Allocator.Error!text.GlyphImage {
    return appendBox(gpa, glyph, size, 1, out);
}

/// `rasterize` for a glyph of a vertical line.
noinline fn rasterizeTurned(gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) Allocator.Error!text.GlyphImage {
    if (key.font.turn() == .upright) {
        const narrow: text.NarrowGlyph = @bitCast(key.glyph);
        return appendBox(gpa, narrow.glyph, key.size, narrow.width(), out);
    }
    const upright = try appendBox(gpa, key.glyph, key.size, 1, out);
    const is_clockwise = key.font.turn() == .clockwise;
    return .{
        .width = upright.height,
        .height = upright.width,
        .bearing_x = if (is_clockwise) 0 else upright.bearing_y,
        .bearing_y = if (is_clockwise) 0 else -@as(i16, @intCast(upright.width)),
        .format = upright.format,
    };
}

/// Appends the texels of `glyph`, a box at `share` of its width.
inline fn appendBox(gpa: Allocator, glyph: u32, size: u32, share: f32, out: *std.ArrayList(u8)) Allocator.Error!text.GlyphImage {
    const format: scene.AtlasFormat = if (glyph >= first_color_code_point) .rgba8 else .a8;
    if (isSpace(glyph)) return .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = format };

    const px = @as(f32, @floatFromInt(size)) / 64;
    const width = @max(1, @as(u16, @round(px / 2 * share)));
    const height = @max(1, @as(u16, @round(px * 0.75)));
    // As the FreeType stack draws none larger than a page.
    if (height > scene.atlas_page_size) return .{ .width = 0, .height = 0, .bearing_x = 0, .bearing_y = 0, .format = format };
    const texel_bytes: usize = switch (format) {
        .a8 => 1,
        .rgba8 => 4,
    };
    try out.appendNTimes(gpa, 0xff, @as(usize, width) * height * texel_bytes);
    return .{
        .width = width,
        .height = height,
        .bearing_x = 0,
        .bearing_y = -@as(i16, @intCast(height)),
        .format = format,
    };
}

/// Appends `width` times `height` bytes of full coverage, a square as solid
/// as a glyph's box, whatever `icon` draws.
pub fn rasterizeIcon(
    stack: *Text,
    gpa: Allocator,
    icon: Icon,
    width: u16,
    height: u16,
    out: *std.ArrayList(u8),
) Allocator.Error!void {
    _ = icon;
    stack.rasterize_icon_calls += 1;
    try out.appendNTimes(gpa, 0xff, @as(usize, width) * height);
}

/// Appends `width` times `height` bytes of full coverage, whatever `drawn`
/// and `paint` say, as `zui.path.element` asks of a stack.
pub fn rasterizePath(
    stack: *Text,
    gpa: Allocator,
    drawn: path.Path,
    paint: path.Paint,
    width: u16,
    height: u16,
    out: *std.ArrayList(u8),
) Allocator.Error!void {
    _ = drawn;
    _ = paint;
    stack.rasterize_path_calls += 1;
    try out.appendNTimes(gpa, 0xff, @as(usize, width) * height);
}

fn isSpace(code_point: u32) bool {
    return switch (code_point) {
        ' ', '\t', '\n', '\r' => true,
        else => false,
    };
}

const Decoded = struct { code_point: u21, len: u3 };

fn decode(bytes: []const u8) Decoded {
    const invalid: Decoded = .{ .code_point = std.unicode.replacement_character, .len = 1 };
    const len = std.unicode.utf8ByteSequenceLength(bytes[0]) catch return invalid;
    if (len > bytes.len) return invalid;
    const code_point: u21 = switch (len) {
        1 => bytes[0],
        2 => std.unicode.utf8Decode2(bytes[0..2].*) catch return invalid,
        3 => std.unicode.utf8Decode3(bytes[0..3].*) catch return invalid,
        4 => std.unicode.utf8Decode4(bytes[0..4].*) catch return invalid,
        else => unreachable,
    };
    return .{ .code_point = code_point, .len = len };
}

test "a code point is one glyph that advances by half the font size" {
    const gpa = std.testing.allocator;
    var stack: Text = try .init(gpa, std.testing.io, .{});
    defer stack.deinit();
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);

    const font = try stack.matchFont(.{});
    try stack.shape(gpa, "a\u{e9}\u{4e2d}!", font, 16, .left_to_right, &glyphs);

    try std.testing.expectEqual(4, glyphs.items.len);
    try std.testing.expectEqual(1, stack.shape_calls);
    const xs = [_]f32{ 0, 8, 16, 24 };
    const clusters = [_]u32{ 0, 1, 3, 6 };
    const code_points = [_]u32{ 'a', 0xe9, 0x4e2d, '!' };
    for (glyphs.items, xs, clusters, code_points) |glyph, x, cluster, code_point| {
        try std.testing.expectEqual(x, glyph.x);
        try std.testing.expectEqual(8, glyph.advance);
        try std.testing.expectEqual(cluster, glyph.cluster);
        try std.testing.expectEqual(code_point, glyph.glyph);
        try std.testing.expectEqual(font, glyph.font);
    }
}

test "a run that reads right to left comes reversed, with its brackets mirrored" {
    const gpa = std.testing.allocator;
    var stack: Text = try .init(gpa, std.testing.io, .{});
    defer stack.deinit();
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);

    try stack.shape(gpa, "\u{5d0}(\u{5d1}", try stack.matchFont(.{}), 16, .right_to_left, &glyphs);
    const code_points = [_]u32{ 0x5d1, ')', 0x5d0 };
    const clusters = [_]u32{ 3, 2, 0 };
    for (glyphs.items, code_points, clusters, 0..) |glyph, code_point, cluster, index| {
        try std.testing.expectEqual(code_point, glyph.glyph);
        try std.testing.expectEqual(cluster, glyph.cluster);
        try std.testing.expectEqual(8 * @as(f32, @floatFromInt(index)), glyph.x);
    }
}

test "a byte that is not UTF-8 shapes as the replacement character" {
    const gpa = std.testing.allocator;
    var stack: Text = try .init(gpa, std.testing.io, .{});
    defer stack.deinit();
    var glyphs: std.ArrayList(text.ShapedGlyph) = .empty;
    defer glyphs.deinit(gpa);

    try stack.shape(gpa, "a\xffb\xe4", try stack.matchFont(.{}), 10, .left_to_right, &glyphs);

    const code_points = [_]u32{ 'a', 0xfffd, 'b', 0xfffd };
    try std.testing.expectEqual(code_points.len, glyphs.items.len);
    for (glyphs.items, code_points) |glyph, code_point| try std.testing.expectEqual(code_point, glyph.glyph);
}

test "a glyph rasterizes as a solid box on the baseline" {
    const gpa = std.testing.allocator;
    var stack: Text = try .init(gpa, std.testing.io, .{});
    defer stack.deinit();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);
    const font = try stack.matchFont(.{});
    const size = text.GlyphKey.sizeFromPixels(16);

    const box = try stack.rasterize(gpa, .{ .font = font, .glyph = 'a', .size = size, .subpixel_x = 0 }, &bytes);
    try std.testing.expectEqual(text.GlyphImage{ .width = 8, .height = 12, .bearing_x = 0, .bearing_y = -12, .format = .a8 }, box);
    try std.testing.expectEqual(8 * 12, bytes.items.len);
    try std.testing.expect(std.mem.allEqual(u8, bytes.items, 0xff));

    bytes.clearRetainingCapacity();
    const space = try stack.rasterize(gpa, .{ .font = font, .glyph = ' ', .size = size, .subpixel_x = 0 }, &bytes);
    try std.testing.expectEqual(0, space.width);
    try std.testing.expectEqual(0, bytes.items.len);

    const color = try stack.rasterize(gpa, .{ .font = font, .glyph = 0x1F600, .size = size, .subpixel_x = 0 }, &bytes);
    try std.testing.expectEqual(.rgba8, color.format);
    try std.testing.expectEqual(8 * 12 * 4, bytes.items.len);
    try std.testing.expectEqual(3, stack.rasterize_calls);
}

test "an icon rasterizes as solid coverage of the size asked" {
    const gpa = std.testing.allocator;
    var stack: Text = try .init(gpa, std.testing.io, .{});
    defer stack.deinit();
    var bytes: std.ArrayList(u8) = .empty;
    defer bytes.deinit(gpa);

    try stack.rasterizeIcon(gpa, @import("../icon.zig").set.check, 32, 16, &bytes);
    try std.testing.expectEqual(32 * 16, bytes.items.len);
    try std.testing.expect(std.mem.allEqual(u8, bytes.items, 0xff));
    try std.testing.expectEqual(1, stack.rasterize_icon_calls);
    try std.testing.expectEqual(0, stack.rasterize_calls);
}

test "requests that differ match different faces" {
    var stack: Text = try .init(std.testing.allocator, std.testing.io, .{});
    defer stack.deinit();
    const regular = try stack.matchFont(.{});
    try std.testing.expectEqual(regular, try stack.matchFont(.{}));
    try std.testing.expect(regular != try stack.matchFont(.{ .weight = .bold }));
    try std.testing.expect(regular != try stack.matchFont(.{ .italic = true }));
    try std.testing.expect(regular != try stack.matchFont(.{ .family = .mono }));
    try std.testing.expectEqual(5, stack.match_calls);
}

comptime {
    text.check(Text);
}
