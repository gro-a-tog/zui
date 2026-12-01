//! The native rasterizer of the paths a view's code builds. The core hands
//! over a path in device pixels with its dashes cut, as
//! `zui.path.element` says, and this fills or strokes it with FreeType, the
//! rasterizer that draws glyphs and icons, into coverage for the `a8`
//! atlas.
//!
//! The text stack holds it, since it holds FreeType, and answers
//! `rasterizePath` with it, as it answers `rasterizeIcon` with `Icons.zig`,
//! on which this is modelled. Its lists keep their capacity, as those of
//! std/array_list.zig do, so a raster after the first allocates only in
//! FreeType.

const Paths = @This();

const std = @import("std");
const Allocator = std.mem.Allocator;
const zui = @import("zui");
const freetype = @import("ffi/freetype.zig");
const path_ffi = @import("ffi/path.zig");

/// Made with the first path, so a stack that draws none makes none.
rasterizer: ?path_ffi.Rasterizer = null,

pub const Error = path_ffi.Error;

pub fn deinit(paths: *Paths, gpa: Allocator) void {
    if (paths.rasterizer) |*rasterizer| rasterizer.deinit(gpa);
    paths.* = undefined;
}

/// Appends the coverage of `drawn`, filled or stroked as `paint` says, in a
/// raster `width` by `height` pixels, to `out`, row by row from the top.
/// `keep` grows what the rasterizer keeps, and `gpa` grows `out`.
pub fn rasterize(
    paths: *Paths,
    library: freetype.Library,
    keep: Allocator,
    gpa: Allocator,
    drawn: zui.path.Path,
    paint: zui.path.Paint,
    width: u16,
    height: u16,
    out: *std.ArrayList(u8),
) Error!void {
    const rasterizer = if (paths.rasterizer) |*made| made else made: {
        paths.rasterizer = try .init(library);
        break :made &paths.rasterizer.?;
    };
    const coverage = try out.addManyAsSlice(gpa, @as(usize, width) * height);
    @memset(coverage, 0);
    const bitmap: path_ffi.Bitmap = .{ .pixels = coverage, .width = width, .height = height };
    switch (paint) {
        .fill => |rule| try rasterizer.fill(library, keep, drawn, rule, bitmap),
        .stroke => |lines| try rasterizer.stroke(library, keep, drawn, lines, bitmap),
    }
}

const testing = std.testing;
const Point = zui.geometry.Point;

/// The software renderer and this text stack, under the frame pipeline a
/// real window runs, as `tests/reftest/main.zig` puts them together.
const Backend = struct {
    pub const Renderer = zui.software.Renderer;
    pub const Text = @import("Text.zig");
};

/// One path a body declares, with a look, in a box of its own.
const Shape = struct {
    path: zui.path.Path,
    box: zui.style.Box,
    look: zui.path.Look,
};

/// A row of shapes on white.
const Row = struct {
    pub const Props = struct { shapes: []const Shape };

    pub fn render(_: *Row, ui: *zui.Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill });
        defer ui.close(row);
        for (props.shapes) |shape| ui.path(shape.path, shape.box, shape.look);
    }
};

/// A window that draws `shapes` once with the software renderer.
const Drawing = struct {
    window: zui.Window(Backend),

    fn init(gpa: Allocator, shapes: []const Shape, width: f32, height: f32) !Drawing {
        var none: void = {};
        var drawing: Drawing = .{ .window = try .initShared(gpa, testing.io, &none, Row, .{ .shapes = shapes }, .{
            .size = .{ .w = width, .h = height },
            .background = .rgb(0xffffff),
        }, .{ .stack = .{ .system_fonts = false } }) };
        errdefer drawing.window.deinit();
        try drawing.window.frame();
        return drawing;
    }

    fn deinit(drawing: *Drawing) void {
        drawing.window.deinit();
    }

    /// How dark the pixel at `x`, `y` is, of 255: 0 for white, 255 for
    /// black.
    fn ink(drawing: *const Drawing, x: u32, y: u32) u8 {
        const renderer = &drawing.window.renderer;
        const pixel = renderer.pixels()[(@as(usize, y) * renderer.size[0] + x) * 4 ..][0..4];
        return 255 - pixel[1];
    }

    /// Writes the picture to the file that `ZUI_PATH_PICTURES` names a
    /// directory for, when it names one, as evidence for a person.
    fn save(drawing: *const Drawing, name: []const u8) !void {
        const directory = testing.environ.getPosix("ZUI_PATH_PICTURES") orelse return;
        var dir = try std.Io.Dir.cwd().createDirPathOpen(testing.io, directory, .{});
        defer dir.close(testing.io);
        const renderer = &drawing.window.renderer;
        try zui.image.writePngFile(testing.allocator, testing.io, dir, name, renderer.size[0], renderer.size[1], renderer.pixels());
    }
};

fn fixed(side: f32) zui.style.Box {
    return .{ .width = .{ .fixed = side }, .height = .{ .fixed = side } };
}

const black: zui.geometry.Color = .rgb(0x000000);

/// A five-pointed star drawn as one contour that crosses itself, whose
/// middle the contour winds around twice, centered at 50, 50.
fn star(gpa: Allocator, builder: *zui.path.Builder) !zui.path.Path {
    builder.clearRetainingCapacity();
    for (0..5) |i| {
        const angle = -std.math.pi / 2.0 + @as(f32, @floatFromInt(i * 2)) * std.math.tau / 5.0;
        const point: Point = .{ .x = 50 + 40 * @cos(angle), .y = 50 + 40 * @sin(angle) };
        if (i == 0) try builder.moveTo(gpa, point) else try builder.lineTo(gpa, point);
    }
    try builder.close(gpa);
    return builder.path();
}

test "a star fills its middle by the nonzero rule and leaves it by the even-odd rule" {
    const gpa = testing.allocator;
    var builder: zui.path.Builder = .empty;
    defer builder.deinit(gpa);
    const drawn = try star(gpa, &builder);
    var drawing: Drawing = try .init(gpa, &.{
        .{ .path = drawn, .box = fixed(100), .look = .{ .fill = black } },
        .{ .path = drawn, .box = fixed(100), .look = .{ .fill = black, .fill_rule = .even_odd } },
    }, 200, 100);
    defer drawing.deinit();
    try drawing.save("fill-rules.png");

    // The middle, which the contour winds around twice.
    try testing.expectEqual(255, drawing.ink(50, 50));
    try testing.expectEqual(0, drawing.ink(150, 50));
    // A point, which it winds around once: filled by both.
    try testing.expectEqual(255, drawing.ink(50, 16));
    try testing.expectEqual(255, drawing.ink(150, 16));
    // Outside, filled by neither.
    try testing.expectEqual(0, drawing.ink(10, 90));
    try testing.expectEqual(0, drawing.ink(110, 90));
}

/// A corner of a right angle at 40, 20: down from 40, 70 and left to
/// 10, 20, which turns its outside up and to the right.
fn corner(gpa: Allocator, builder: *zui.path.Builder) !zui.path.Path {
    builder.clearRetainingCapacity();
    try builder.moveTo(gpa, .{ .x = 40, .y = 70 });
    try builder.lineTo(gpa, .{ .x = 40, .y = 20 });
    try builder.lineTo(gpa, .{ .x = 10, .y = 20 });
    return builder.path();
}

test "a stroke turns a corner in each join, and ends in each cap" {
    const gpa = testing.allocator;
    var builder: zui.path.Builder = .empty;
    defer builder.deinit(gpa);
    const drawn = try corner(gpa, &builder);
    const width = 16;
    var shapes: [6]Shape = undefined;
    for (&shapes, [_]zui.path.Join{ .miter, .round, .bevel, .miter, .miter, .miter }, [_]zui.path.Cap{ .butt, .butt, .butt, .butt, .round, .square }) |*shape, join, cap| {
        shape.* = .{ .path = drawn, .box = fixed(80), .look = .{ .stroke = .{ .color = black, .width = width, .join = join, .cap = cap } } };
    }
    var drawing: Drawing = try .init(gpa, &shapes, 480, 80);
    defer drawing.deinit();
    try drawing.save("joins-caps.png");

    // Each corner's outside reaches to 48, 12. The pixel from 46, 13, near
    // that tip, lies inside the miter alone, and the one from 44, 15 inside
    // the round join too, whose farthest corner is 7.1 from the corner of
    // the path, of the 8 it reaches. A bevel cuts both off along the line
    // from 48, 20 to 40, 12.
    try testing.expectEqual(255, drawing.ink(46, 13));
    try testing.expectEqual(0, drawing.ink(80 + 46, 13));
    try testing.expectEqual(255, drawing.ink(80 + 44, 15));
    try testing.expectEqual(0, drawing.ink(160 + 46, 13));
    try testing.expectEqual(0, drawing.ink(160 + 44, 15));
    // Inside the corner, every join is ink.
    for (0..3) |i| try testing.expectEqual(255, drawing.ink(@intCast(80 * i + 40), 20));

    // Each open end at 10, 20 and 40, 70: a butt stops there, a round cap
    // goes on 8 in a half circle, and a square cap 8 square.
    const butt = 240;
    const round = 320;
    const square = 400;
    try testing.expectEqual(0, drawing.ink(butt + 5, 20));
    try testing.expectEqual(255, drawing.ink(round + 5, 20));
    try testing.expectEqual(255, drawing.ink(square + 5, 20));
    // The pixel from 3, 13, outside the half circle and inside the square.
    try testing.expectEqual(0, drawing.ink(round + 3, 13));
    try testing.expectEqual(255, drawing.ink(square + 3, 13));
    try testing.expectEqual(0, drawing.ink(butt + 40, 74));
    try testing.expectEqual(255, drawing.ink(square + 40, 74));
}

test "a dashed stroke leaves its gaps clear, and its curves follow the path" {
    const gpa = testing.allocator;
    var line: zui.path.Builder = .empty;
    defer line.deinit(gpa);
    try line.moveTo(gpa, .{ .x = 10, .y = 20 });
    try line.lineTo(gpa, .{ .x = 190, .y = 20 });
    var ring: zui.path.Builder = .empty;
    defer ring.deinit(gpa);
    try ring.arc(gpa, .{ .x = 100, .y = 60 }, 15, 0, std.math.tau, false);
    try ring.close(gpa);
    var drawing: Drawing = try .init(gpa, &.{
        .{ .path = line.path(), .box = .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 40 } }, .look = .{ .stroke = .{ .color = black, .width = 6, .dashes = &.{ 20, 10 }, .dash_offset = 0 } } },
    }, 200, 40);
    defer drawing.deinit();
    try drawing.save("dashes.png");

    // Dashes from 10 to 30, 40 to 60, and on, and gaps between.
    for ([_]u32{ 12, 20, 28, 42, 58, 102, 132 }) |x| try testing.expectEqual(255, drawing.ink(x, 20));
    for ([_]u32{ 32, 35, 38, 62, 65, 95, 125 }) |x| try testing.expectEqual(0, drawing.ink(x, 20));
    // Across the line, three pixels each side.
    try testing.expectEqual(255, drawing.ink(20, 17));
    try testing.expectEqual(0, drawing.ink(20, 24));

    var ringed: Drawing = try .init(gpa, &.{
        .{ .path = ring.path(), .box = .{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 120 } }, .look = .{ .stroke = .{ .color = black, .width = 4, .join = .round } } },
    }, 200, 120);
    defer ringed.deinit();
    try ringed.save("ring.png");
    // On the circle at each quarter, and clear in its middle and past it.
    for ([_][2]u32{ .{ 115, 60 }, .{ 100, 75 }, .{ 85, 60 }, .{ 100, 45 } }) |at| try testing.expect(ringed.ink(at[0], at[1]) > 200);
    try testing.expectEqual(0, ringed.ink(100, 60));
    try testing.expectEqual(0, ringed.ink(120, 60));
}

test "a raster after the first allocates nothing on the Zig side" {
    const gpa = testing.allocator;
    var library: freetype.Library = try .init();
    defer library.deinit();
    var paths: Paths = .{};
    defer paths.deinit(gpa);
    var out: std.ArrayList(u8) = .empty;
    defer out.deinit(gpa);
    var builder: zui.path.Builder = .empty;
    defer builder.deinit(gpa);
    const drawn = try star(gpa, &builder);
    const lines: zui.path.Paint = .{ .stroke = .{ .width = 3, .join = .round, .cap = .round, .miter_limit = 4 } };

    try paths.rasterize(library, gpa, gpa, drawn, lines, 100, 100, &out);
    const first = try gpa.dupe(u8, out.items);
    defer gpa.free(first);
    out.clearRetainingCapacity();
    try paths.rasterize(library, gpa, gpa, drawn, .{ .fill = .nonzero }, 100, 100, &out);
    out.clearRetainingCapacity();

    var failing: std.testing.FailingAllocator = .init(gpa, .{ .fail_index = 0 });
    try paths.rasterize(library, failing.allocator(), gpa, drawn, lines, 100, 100, &out);
    try testing.expectEqualSlices(u8, first, out.items);
    try testing.expectEqual(0, failing.allocations);
}
