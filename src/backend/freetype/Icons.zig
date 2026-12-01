//! The native rasterizer of zui's icons. The core reads an icon into
//! outlines, `zui.icon.decode`, and this fills each with FreeType, the
//! rasterizer that draws glyphs, into coverage for the `a8` atlas.
//!
//! The text stack holds it, since it holds FreeType, and answers
//! `rasterizeIcon` with it. Its lists keep their capacity, as those of
//! std/array_list.zig do, so a raster after the first allocates only in
//! the parser and in FreeType.

const Icons = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const freetype = @import("ffi/freetype.zig");
const outline = @import("ffi/outline.zig");

/// Made with the first icon, so a stack that draws none makes none.
rasterizer: ?outline.Rasterizer = null,
/// The shape being drawn, as the core hands it over.
shape: zui.icon.Outline = .empty,
/// The coverage of one shape, before it is laid over the icon.
layer: std.ArrayList(u8) = .empty,

pub const Error = zui.icon.DecodeError || outline.Error;

pub fn deinit(icons: *Icons, gpa: Allocator) void {
    if (icons.rasterizer) |*rasterizer| rasterizer.deinit(gpa);
    icons.shape.deinit(gpa);
    icons.layer.deinit(gpa);
    icons.* = undefined;
}

/// Appends the coverage of `icon` drawn `width` by `height` pixels to
/// `out`, row by row from the top. `keep` grows what the rasterizer keeps,
/// and `gpa` grows `out`.
pub fn rasterize(
    icons: *Icons,
    library: freetype.Library,
    keep: Allocator,
    gpa: Allocator,
    icon: zui.icon.Icon,
    width: u16,
    height: u16,
    out: *std.ArrayList(u8),
) Error!void {
    const rasterizer = if (icons.rasterizer) |*made| made else made: {
        icons.rasterizer = try .init(library);
        break :made &icons.rasterizer.?;
    };
    const count = @as(usize, width) * height;
    try icons.layer.resize(keep, count);
    const coverage = try out.addManyAsSlice(gpa, count);
    @memset(coverage, 0);
    var painter: Painter = .{
        .rasterizer = rasterizer,
        .library = library,
        .gpa = keep,
        .coverage = coverage,
        .layer = .{ .pixels = icons.layer.items, .width = width, .height = height },
    };
    try zui.icon.decode(keep, icon, width, height, &icons.shape, &painter);
}

/// Draws each shape `zui.icon.decode` hands it into a layer, and lays the
/// layer over the icon's coverage at the shape's opacity.
const Painter = struct {
    rasterizer: *outline.Rasterizer,
    library: freetype.Library,
    gpa: Allocator,
    coverage: []u8,
    layer: outline.Bitmap,

    pub fn fill(painter: *Painter, shape: *const zui.icon.Outline, opacity: u8) outline.Error!void {
        @memset(painter.layer.pixels, 0);
        try painter.rasterizer.fill(painter.library, painter.gpa, shape, painter.layer);
        painter.compose(opacity);
    }

    pub fn stroke(painter: *Painter, shape: *const zui.icon.Outline, width: f32, opacity: u8) outline.Error!void {
        @memset(painter.layer.pixels, 0);
        try painter.rasterizer.stroke(painter.library, painter.gpa, shape, width, painter.layer);
        painter.compose(opacity);
    }

    /// Lays the layer over the coverage, as one coat of paint over another.
    fn compose(painter: *Painter, opacity: u8) void {
        for (painter.coverage, painter.layer.pixels) |*texel, drawn| {
            const source = (@as(u32, drawn) * opacity + 127) / 255;
            texel.* = @intCast(source + (@as(u32, texel.*) * (255 - source) + 127) / 255);
        }
    }
};

/// The icon sizes the tests draw, in pixels.
const test_sizes = [_]u16{ 16, 24, 48 };

/// The mean of the absolute differences between `drawn` and the alpha of
/// the RGBA pixels of `expected`, of 255.
fn meanDifference(drawn: []const u8, expected: zui.image.Image) f32 {
    var sum: u64 = 0;
    for (drawn, 0..) |texel, i| {
        const alpha = expected.pixels[i * 4 + 3];
        sum += @abs(@as(i32, texel) - alpha);
    }
    return @as(f32, @floatFromInt(sum)) / @as(f32, @floatFromInt(drawn.len));
}

test "each icon drawn at 16, 24 and 48 pixels is within 3 of 255 of rsvg-convert" {
    // The fixtures are what `rsvg-convert -w <size> -h <size>` drew from
    // the SVG files in `assets/icons/`: black lines on clear, so their alpha
    // is the coverage.
    const gpa = std.testing.allocator;
    var library: freetype.Library = try .init();
    defer library.deinit();
    var icons: Icons = .{};
    defer icons.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);

    var worst: f32 = 0;
    inline for (comptime std.meta.declarations(zui.icon.set)) |name| {
        inline for (test_sizes) |size| {
            out.clearRetainingCapacity();
            try icons.rasterize(library, gpa, gpa, @field(zui.icon.set, name), size, size, &out);
            try std.testing.expectEqual(@as(usize, size) * size, out.items.len);
            var expected = try zui.image.decode(gpa, @embedFile(std.fmt.comptimePrint("testdata/icons/{s}-{d}.png", .{ name, size })));
            defer expected.deinit(gpa);
            try std.testing.expectEqual(size, expected.width);
            const difference = meanDifference(out.items, expected);
            if (difference > 3) {
                std.debug.print("{s} at {d}: {d:.2} of 255 from rsvg-convert\n", .{ name, size, difference });
                return error.TestUnexpectedResult;
            }
            worst = @max(worst, difference);
        }
    }
    // Something was drawn: an empty raster would differ by the ink alone.
    try std.testing.expect(worst > 0);
}

test "a raster after the first allocates nothing on the Zig side" {
    const gpa = std.testing.allocator;
    var library: freetype.Library = try .init();
    defer library.deinit();
    var icons: Icons = .{};
    defer icons.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);

    try icons.rasterize(library, gpa, gpa, zui.icon.set.search, 48, 48, &out);
    const first = try gpa.dupe(u8, out.items);
    defer gpa.free(first);
    out.clearRetainingCapacity();

    // The parser takes its tables from the allocator on every raster, so
    // only the lists the rasterizer keeps are counted here.
    var counting: std.testing.FailingAllocator = .init(gpa, .{});
    try icons.rasterize(library, counting.allocator(), gpa, zui.icon.set.check, 48, 48, &out);
    const kept_allocations = counting.allocations;
    out.clearRetainingCapacity();
    try icons.rasterize(library, counting.allocator(), gpa, zui.icon.set.search, 48, 48, &out);
    try std.testing.expectEqualSlices(u8, first, out.items);
    // Each raster parses the document again: its color table and its
    // buffer, and nothing more.
    try std.testing.expectEqual(kept_allocations * 2, counting.allocations);
}
