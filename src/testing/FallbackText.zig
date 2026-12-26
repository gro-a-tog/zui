//! The text stack of `Text` with what a stack of real fonts adds: faces it
//! falls back to, families a sheet names, and pixels that tell one glyph
//! from another. The tests share this one type, since each type of a text
//! stack compiles the layout again.

const std = @import("std");
const Allocator = std.mem.Allocator;
const text = @import("../text.zig");
const Text = @import("Text.zig");
const FallbackText = @This();

inner: Text,
/// How many glyphs a fallback face drew.
runs: u32 = 0,
/// The families `addFamily` was told, the first `families_len` of them.
families: [4]text.Family = undefined,
families_len: usize = 0,

pub const Options = Text.Options;

/// The face of "W", which reaches 16 above the baseline and 8 below at 16
/// pixels, where the font reaches 12 and 4.
pub const tall_face: text.FontId = text.FontId.fromIndex(text.FontId.max_count - 1).?;
/// The face of "V", which has the metrics of the font.
pub const twin_face: text.FontId = text.FontId.fromIndex(text.FontId.max_count - 2).?;

pub fn init(gpa: Allocator, io: std.Io, options: Options) !FallbackText {
    return .{ .inner = try .init(gpa, io, options) };
}

pub fn deinit(stack: *FallbackText) void {
    stack.inner.deinit();
    stack.* = undefined;
}

pub fn matchFont(stack: *FallbackText, font: text.Font) !text.FontId {
    return stack.inner.matchFont(font);
}

pub fn metrics(stack: *FallbackText, font: text.FontId, px: f32) text.Metrics {
    if (font == tall_face) return .{ .ascent = px, .descent = px / 2, .line_gap = 0 };
    return stack.inner.metrics(font, px);
}

pub fn shape(
    stack: *FallbackText,
    gpa: Allocator,
    line: []const u8,
    font: text.FontId,
    px: f32,
    direction: text.Direction,
    out: *std.ArrayList(text.ShapedGlyph),
) !void {
    const first = out.items.len;
    try stack.inner.shape(gpa, line, font, px, direction, out);
    stack.fallBack(out.items[first..]);
}

fn fallBack(stack: *FallbackText, glyphs: []text.ShapedGlyph) void {
    for (glyphs) |*glyph| {
        glyph.font = switch (glyph.glyph) {
            'V' => twin_face,
            'W' => tall_face,
            else => continue,
        };
        stack.runs +%= 1;
    }
}

/// `shape`, with an upright glyph as `Text.shapeWith` stands it.
pub fn shapeWith(
    stack: *FallbackText,
    gpa: Allocator,
    line: []const u8,
    font: text.FontId,
    px: f32,
    direction: text.Direction,
    options: text.ShapeOptions,
    out: *std.ArrayList(text.ShapedGlyph),
) !void {
    const first = out.items.len;
    try stack.inner.shapeWith(gpa, line, font, px, direction, options, out);
    stack.fallBack(out.items[first..]);
}

/// A solid box in the shade of the glyph.
pub fn rasterize(stack: *FallbackText, gpa: Allocator, key: text.GlyphKey, out: *std.ArrayList(u8)) !text.GlyphImage {
    const first = out.items.len;
    const image = try stack.inner.rasterize(gpa, key, out);
    @memset(out.items[first..], shadeOf(key.glyph));
    return image;
}

/// What white text shows for `glyph` over a black background.
pub fn shadeOf(glyph: u32) u8 {
    return @truncate(glyph *% 29);
}

pub fn fallbacks(stack: *const FallbackText) u32 {
    return stack.runs;
}

/// Keeps `family`, and says whether it is new.
pub fn addFamily(stack: *FallbackText, family: text.Family, _: []const text.Family.Entry) !bool {
    if (std.mem.findScalar(text.Family, stack.families[0..stack.families_len], family) != null) return false;
    stack.families[stack.families_len] = family;
    stack.families_len += 1;
    return true;
}
