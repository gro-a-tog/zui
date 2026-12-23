//! Tests of the pictures that a sheet's layers name, read from the software
//! renderer: `image-set()`, `image-rendering` and `image-orientation`.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
const style = @import("../style.zig");
const Tape = @import("../Tape.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
const lime: Color = .rgb(0x00ff00);

/// A view of one element of the class `box`, 40 pixels square.
const One = struct {
    pub const Props = struct {};

    pub fn render(_: *One, ui: *Ui, _: Props) !void {
        ui.close(ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("box")} }));
    }
};

fn open(gpa: std.mem.Allocator, sheet: []const u8, scale: f32) !Window {
    var window: Window = try .init(gpa, testing.io, One, .{}, .{ .size = .{ .w = 40, .h = 40 }, .scale = scale, .sheet = sheet });
    errdefer window.deinit();
    window.core.scene.background = .rgb(0xffffff);
    try window.frame();
    return window;
}

fn expectPixel(window: *const Window, x: usize, y: usize, expected: Color) !void {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    try testing.expectEqual(expected, Color{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] });
}

/// A PNG of two texels beside each other, as a `data:` URL. `exif` goes in an
/// `eXIf` chunk of its own.
fn pairUrl(arena: std.mem.Allocator, left: Color, right: Color, exif: ?[]const u8) ![]const u8 {
    var pixels = [_]u8{ left.r, left.g, left.b, 255, right.r, right.g, right.b, 255 };
    var file: std.ArrayList(u8) = .empty;
    try file.appendSlice(arena, try image.encodePng(arena, 2, 1, &pixels));
    if (exif) |data| {
        const chunk = try std.mem.concat(arena, u8, &.{ "eXIf", data });
        const ihdr_end = 8 + 12 + 13;
        try file.insertSlice(arena, ihdr_end, &std.mem.toBytes(std.mem.nativeToBig(u32, std.hash.Crc32.hash(chunk))));
        try file.insertSlice(arena, ihdr_end, chunk);
        try file.insertSlice(arena, ihdr_end, &std.mem.toBytes(std.mem.nativeToBig(u32, @intCast(data.len))));
    }
    const encoder = std.base64.standard.Encoder;
    const text = try arena.alloc(u8, encoder.calcSize(file.items.len));
    return std.fmt.allocPrint(arena, "data:image/png;base64,{s}", .{encoder.encode(text, file.items)});
}

test "an image-set() draws the picture of the window's scale at its resolution, and another once the scale changes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const sheet = try std.fmt.allocPrint(arena.allocator(), ".box {{ background: image-set(\"{s}\" 0.05x, \"{s}\" 2x) no-repeat; image-rendering: pixelated }}", .{
        try pairUrl(arena.allocator(), red, red, null), try pairUrl(arena.allocator(), blue, blue, null),
    });
    var window = try open(testing.allocator, sheet, 0.05);
    defer window.deinit();
    // At its resolution of a twentieth, a texel is 20 logical pixels.
    try expectPixel(&window, 1, 0, red);
    try window.dispatch(.{ .resize = .{ .size = .{ .w = 40, .h = 40 }, .scale = 2 } });
    try window.frame();
    // Its two texels are one logical pixel, and one down is half of one.
    try expectPixel(&window, 0, 0, blue);
    try expectPixel(&window, 1, 0, blue);
    try expectPixel(&window, 4, 0, .rgb(0xffffff));
}

test "image-rendering: pixelated keeps the texels of a layer, a border image and a mask sharp" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const url = try pairUrl(arena.allocator(), red, blue, null);
    const sheet = try std.fmt.allocPrint(arena.allocator(), ".box {{ background: url({s}) 0 0 / 40px 40px; image-rendering: pixelated }}", .{url});
    var window = try open(testing.allocator, sheet, 1);
    defer window.deinit();
    try expectPixel(&window, 19, 20, red);
    try expectPixel(&window, 20, 20, blue);

    const bordered = try std.fmt.allocPrint(arena.allocator(), ".box {{ border: 10px solid; border-image: url({s}) 0 fill; image-rendering: crisp-edges }}", .{url});
    var framed = try open(testing.allocator, bordered, 1);
    defer framed.deinit();
    try expectPixel(&framed, 19, 20, red);
    try expectPixel(&framed, 20, 20, blue);
}

test "a layer's picture is upright by its file's Exif data, and as the file keeps it with image-orientation: none" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    // An orientation of 6: the first row is the scene's right side.
    const url = try pairUrl(arena.allocator(), red, lime, "MM\x00*\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00\x00\x00\x00\x00");
    const upright = try std.fmt.allocPrint(arena.allocator(), ".box {{ background: url({s}) 0 0 / 40px 40px; image-rendering: pixelated }}", .{url});
    var window = try open(testing.allocator, upright, 1);
    defer window.deinit();
    try expectPixel(&window, 5, 5, red);
    try expectPixel(&window, 35, 5, red);
    try expectPixel(&window, 5, 35, lime);

    const stored = try std.fmt.allocPrint(arena.allocator(), ".box {{ background: url({s}) 0 0 / 40px 40px; image-rendering: pixelated; image-orientation: none }}", .{url});
    var kept = try open(testing.allocator, stored, 1);
    defer kept.deinit();
    try expectPixel(&kept, 5, 35, red);
    try expectPixel(&kept, 35, 5, lime);
}
