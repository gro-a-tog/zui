//! The seam to a text stack.
//!
//! A text stack finds fonts, measures them, shapes a line of text into
//! positioned glyphs, and rasterizes one glyph. The core does the rest. A
//! stack is a type that `check` accepts, chosen at compile time.

const std = @import("std");
const geometry = @import("geometry.zig");
const scene = @import("scene.zig");

/// Which way a run of text reads, which `shape` takes.
pub const Direction = bidi.Direction;

/// A face that a stack loaded. A stack hands these out from `matchFont` and
/// from shaping, when a glyph comes from a fallback face.
pub const FontId = enum(u16) { _ };

/// A font family: one of three generic families, or a family named when the
/// stack was set up.
pub const Family = enum(u32) {
    sans,
    serif,
    mono,
    _,

    /// A family by name. The stack must have been given the same name in its
    /// options.
    pub fn named(name: []const u8) Family {
        return @fromBackingInt(@as(u32, @truncate(std.hash.Wyhash.hash(0, name))) | (1 << 31));
    }
};

/// A request for a font. It is a small value, so declaring text never calls
/// the stack.
pub const Font = struct {
    family: Family = .sans,
    weight: Weight = .regular,
    italic: bool = false,

    pub const Weight = enum(u8) { regular, medium, semibold, bold };
};

/// Vertical metrics of a face at one size, in device pixels. `ascent` and
/// `descent` are distances from the baseline, both positive.
pub const Metrics = struct {
    ascent: f32,
    descent: f32,
    line_gap: f32,
};

/// What a face says, at one size in device pixels, of the lines CSS Text
/// Decoration draws with its text, as OpenType's `post` and `OS/2` tables
/// give them and Skia reads them for WebKit. A thickness of 0 is one the
/// face does not give, and its position is then 0 too.
pub const DecorationMetrics = struct {
    /// How far below the baseline the top of the underline lies.
    underline_position: f32 = 0,
    underline_thickness: f32 = 0,
    /// How far above the baseline the top of the strikeout lies.
    strikeout_position: f32 = 0,
    strikeout_thickness: f32 = 0,
};

/// One glyph of a shaped line, in visual order. Positions are in device
/// pixels from the line's origin on the baseline, with y growing downward.
pub const ShapedGlyph = struct {
    glyph: u32,
    /// The face the glyph comes from, which differs from the requested one
    /// when the stack fell back.
    font: FontId,
    x: f32,
    y: f32,
    advance: f32,
    /// The byte offset in the line of the text this glyph came from.
    cluster: u32,
};

/// One rasterized glyph: a face, a glyph, a size in sixty-fourths of a device
/// pixel, and a horizontal offset in quarters of a pixel.
pub const GlyphKey = struct {
    font: FontId,
    glyph: u32,
    size: u32,
    subpixel_x: u2,

    /// The key's size for a font size in device pixels.
    pub fn sizeFromPixels(px: f32) u32 {
        return @round(px * 64);
    }
};

/// The bitmap of one glyph. `bearing_x` and `bearing_y` are the offsets from
/// the glyph's origin on the baseline to the bitmap's top-left corner, with y
/// growing downward.
pub const GlyphImage = struct {
    width: u16,
    height: u16,
    bearing_x: i16,
    bearing_y: i16,
    format: scene.AtlasFormat,
};

/// Fails to compile unless `Stack` is a text stack. A stack declares:
///
///     Options, a struct whose fields all have defaults
///     init(gpa: Allocator, io: std.Io, options: Options) !Stack
///     deinit(stack: *Stack) void
///     matchFont(stack: *Stack, font: Font) !FontId
///     metrics(stack: *Stack, font: FontId, px: f32) Metrics
///     shape(stack: *Stack, gpa: Allocator, line: []const u8, font: FontId, px: f32, direction: Direction, out: *std.ArrayList(ShapedGlyph)) !void
///     rasterize(stack: *Stack, gpa: Allocator, key: GlyphKey, out: *std.ArrayList(u8)) !GlyphImage
///
/// `px` is the font size in device pixels. `shape` appends the glyphs of one
/// run of UTF-8 with no line break in it, all at one embedding level, which
/// reads in `direction`: in visual order, so a run that reads right to left
/// comes out with its last character first, and with each character that
/// has a Bidi_Mirroring_Glyph drawn as that glyph in such a run, as rule L4
/// of UAX #9 asks. The core finds the runs and puts them in order.
/// `rasterize` appends the bitmap row by row: one byte a texel for `a8`,
/// four for `rgba8`.
pub fn check(comptime Stack: type) void {
    inline for (.{ "Options", "init", "deinit", "matchFont", "metrics", "shape", "rasterize" }) |name| {
        if (!@hasDecl(Stack, name)) @compileError(@typeName(Stack) ++ " is not a text stack: it has no `" ++ name ++ "`");
    }
}

/// A line that `System.line` found or shaped: a text in one font, at one
/// size, with one distance between its rows. A reference to a line that was
/// evicted since reads as a miss.
pub const LineRef = struct {
    index: u32,
    generation: u32,

    /// A reference to no line.
    pub const none: LineRef = .{ .index = std.math.maxInt(u32), .generation = 0 };
};

/// Where `System.emit` draws a line, and how.
pub const EmitOptions = struct {
    /// The top-left corner of the first row, in logical pixels.
    origin: geometry.Point = .{},
    /// The color of the text. A color glyph keeps its own colors and takes
    /// the alpha.
    color: geometry.Color,
    /// Device pixels for each logical pixel.
    scale: f32 = 1,
    /// The width the rows wrap to, in device pixels, as `System.measure`
    /// takes it. Null leaves only the hard line breaks.
    width: ?f32 = null,
    /// What becomes of a row that does not fit `width`: whether rows wrap,
    /// how many are kept, and whether a cut row ends in an ellipsis.
    cut: wrap.Cut = .{},
};

/// A text stack and the caches in front of it: the line cache, wrapping, the
/// atlas and glyph records.
pub const System = @import("text/system.zig").System;
pub const Atlas = @import("text/Atlas.zig");
pub const LineCache = @import("text/LineCache.zig");
pub const bidi = @import("text/bidi.zig");
pub const line_break = @import("text/line_break.zig");
pub const spacing = @import("text/spacing.zig");
pub const transform = @import("text/transform.zig");
pub const wrap = @import("text/wrap.zig");

test Family {
    try std.testing.expect(Family.named("Inter") != Family.named("Iosevka"));
    try std.testing.expect(Family.named("Inter") != .sans);
    try std.testing.expectEqual(Family.named("Inter"), Family.named("Inter"));
}

test GlyphKey {
    try std.testing.expectEqual(832, GlyphKey.sizeFromPixels(13));
    try std.testing.expectEqual(1296, GlyphKey.sizeFromPixels(20.25));
}

test {
    _ = Atlas;
    _ = LineCache;
    _ = bidi;
    _ = @import("text/element.zig");
    _ = @import("text/system.zig");
    _ = @import("text/test.zig");
    _ = @import("text/spacing_test.zig");
    _ = spacing;
    _ = transform;
    _ = wrap;
    _ = @import("testing/Text.zig");
}
