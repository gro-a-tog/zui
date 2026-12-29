//! Tests of the pictures that a sheet's layers name and of what a sheet asks
//! of an element that draws one, read from the software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const style = @import("../style.zig");
const image = @import("../image.zig");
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
    return arena.print("data:image/png;base64,{s}", .{encoder.encode(text, file.items)});
}

test "an image-set() draws the picture of the window's scale at its resolution, and another once the scale changes" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const sheet = try arena.allocator().print(".box {{ background: image-set(\"{s}\" 0.05x, \"{s}\" 2x) no-repeat; image-rendering: pixelated }}", .{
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
    const sheet = try arena.allocator().print(".box {{ background: url({s}) 0 0 / 40px 40px; image-rendering: pixelated }}", .{url});
    var window = try open(testing.allocator, sheet, 1);
    defer window.deinit();
    try expectPixel(&window, 19, 20, red);
    try expectPixel(&window, 20, 20, blue);

    const bordered = try arena.allocator().print(".box {{ border: 10px solid; border-image: url({s}) 0 fill; image-rendering: crisp-edges }}", .{url});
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
    const upright = try arena.allocator().print(".box {{ background: url({s}) 0 0 / 40px 40px; image-rendering: pixelated }}", .{url});
    var window = try open(testing.allocator, upright, 1);
    defer window.deinit();
    try expectPixel(&window, 5, 5, red);
    try expectPixel(&window, 35, 5, red);
    try expectPixel(&window, 5, 35, lime);

    const stored = try arena.allocator().print(".box {{ background: url({s}) 0 0 / 40px 40px; image-rendering: pixelated; image-orientation: none }}", .{url});
    var kept = try open(testing.allocator, stored, 1);
    defer kept.deinit();
    try expectPixel(&kept, 5, 35, red);
    try expectPixel(&kept, 35, 5, lime);
}

/// An element of the class `box` that holds a picture 20 pixels square, both
/// in one of the class `holder`.
const Held = struct {
    pub const Props = struct { bytes: []const u8 };

    pub fn render(_: *Held, ui: *Ui, props: Props) !void {
        const holder = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("holder")} });
        defer ui.close(holder);
        const box = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("box")} });
        defer ui.close(box);
        _ = ui.image(.{ .bytes = props.bytes }, .{ .classes = &.{.fromName("picture")} }, .{});
    }
};

test "a picture and a layer inherit image-rendering and image-orientation (css-images-3 §the-image-rendering)" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const url = try pairUrl(arena.allocator(), red, lime, "MM\x00*\x00\x00\x00\x08\x00\x01\x01\x12\x00\x03\x00\x00\x00\x01\x00\x06\x00\x00\x00\x00\x00\x00");
    const sheet = try arena.allocator().print(".box {{ background: url({s}) 0 0 / 40px 40px }} .picture {{ width: 20px; height: 20px; image-rendering: inherit }} .holder:hover {{ image-rendering: pixelated; image-orientation: none }}", .{url});
    const bytes = try image.encodePng(arena.allocator(), 2, 1, &.{ 255, 0, 0, 255, 0, 255, 0, 255 });
    var window: Window = try .init(testing.allocator, testing.io, Held, .{ .bytes = bytes }, .{ .size = .{ .w = 40, .h = 40 }, .sheet = sheet });
    defer window.deinit();
    try window.frame();
    try expectPixel(&window, 30, 0, red);
    try expectPixel(&window, 30, 39, lime);
    try window.dispatch(.{ .pointer_move = .{ .x = 20, .y = 20 } });
    try window.frame();
    try expectPixel(&window, 19, 30, red);
    try expectPixel(&window, 20, 30, lime);
    try expectPixel(&window, 9, 10, red);
    try expectPixel(&window, 10, 10, lime);

    var smooth: Window = try .init(testing.allocator, testing.io, Held, .{ .bytes = bytes }, .{ .size = .{ .w = 40, .h = 40 }, .sheet = ".holder { image-rendering: pixelated } .picture { width: 20px; height: 20px; image-rendering: initial }" });
    defer smooth.deinit();
    try smooth.frame();
    try expectPixel(&smooth, 9, 10, .rgb(0x8c7300));
}

/// An element of the class `box` whose body says how the picture of its layer
/// is drawn, in one of the class `holder`.
const Sharp = struct {
    pub const Props = struct { layers: []const style.Background };

    pub fn render(_: *Sharp, ui: *Ui, props: Props) !void {
        const holder = ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("holder")} });
        defer ui.close(holder);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .backgrounds = props.layers, .images = &.{ .rendering = .pixelated }, .classes = &.{.fromName("box")} }));
    }
};

test "the image-rendering that a body gives stays under a mask and inside another" {
    var arena: std.heap.ArenaAllocator = .init(testing.allocator);
    defer arena.deinit();
    const layers = [_]style.Background{.{
        .image = .{ .url = try pairUrl(arena.allocator(), red, lime, null) },
        .size = .{ .size = .{ .width = .{ .length = .share(1) }, .height = .{ .length = .share(1) } } },
    }};
    var window: Window = try .init(testing.allocator, testing.io, Sharp, .{ .layers = &layers }, .{ .size = .{ .w = 40, .h = 40 }, .sheet = ".holder { image-rendering: smooth } .box { mask-image: linear-gradient(#000, #000) }" });
    defer window.deinit();
    try window.frame();
    try expectPixel(&window, 19, 20, red);
    try expectPixel(&window, 20, 20, lime);
}

/// A line of the class `line` with two elements that draw the picture `bytes`,
/// of the class `picture`.
const Line = struct {
    pub const Props = struct { bytes: []const u8, images: ?*const style.Images };

    pub fn render(_: *Line, ui: *Ui, props: Props) !void {
        const line = ui.openParagraph(.{ .classes = &.{.fromName("line")} }, .{});
        defer ui.closeParagraph(line);
        for (0..2) |_| _ = ui.image(.{ .bytes = props.bytes }, .{ .classes = &.{.fromName("picture")}, .images = props.images }, .{});
    }
};

const white: Color = .rgb(0xffffff);
const black: Color = .rgb(0x000000);

/// Draws a `Line` of a picture whose quarters, 2 texels square, are red, blue,
/// lime and black from the top left on, whose body gives it `images`, under
/// `sheet`, and compares the pixel at each place.
fn expectPictures(images: ?*const style.Images, sheet: []const u8, expected: []const struct { u8, u8, Color }) !void {
    const quarters = [_]Color{ red, blue, lime, black };
    var texels: [16][4]u8 = undefined;
    for (&texels, 0..) |*texel, i| {
        const color = quarters[(i / 8) * 2 + (i % 4) / 2];
        texel.* = .{ color.r, color.g, color.b, 255 };
    }
    const bytes = try image.encodePng(testing.allocator, 4, 4, std.mem.sliceAsBytes(&texels));
    defer testing.allocator.free(bytes);
    var window: Window = try .init(testing.allocator, testing.io, Line, .{ .bytes = bytes, .images = images }, .{ .size = .{ .w = 40, .h = 40 }, .sheet = sheet });
    defer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    for (expected) |place| {
        errdefer std.debug.print("{s}\nat {d}, {d}\n", .{ sheet, place[0], place[1] });
        try expectPixel(&window, place[0], place[1], place[2]);
    }
}

test "a line holds an inline picture whole" {
    try expectPictures(null, ".picture { display: inline; vertical-align: top }", &.{
        .{ 0, 0, red }, .{ 3, 0, blue }, .{ 0, 3, lime }, .{ 4, 0, red }, .{ 7, 3, black }, .{ 8, 0, white },
    });
}

test "a picture whose lines run down keeps a line that fits it as wide as its natural width, whatever share it may be wide (css-sizing-3 §2.1, §5.2.2)" {
    const line = ".line { width: min-content } .picture { display: inline-block; vertical-align: top; writing-mode: vertical-rl; ";
    inline for (.{ "max-width: 50%; height: auto }", "width: 50%; height: auto }" }) |share| {
        try expectPictures(null, line ++ share, &.{ .{ 0, 0, red }, .{ 1, 0, blue }, .{ 2, 0, red }, .{ 3, 1, black }, .{ 4, 0, white }, .{ 0, 2, white } });
    }
}

test "object-view-box sizes and draws a picture as the rectangle it shows, which has an area (css-images-5 §object-view-box)" {
    try expectPictures(null, ".picture { display: inline-block; vertical-align: top; object-view-box: inset(50% 0 0 50%) }", &.{ .{ 0, 0, black }, .{ 1, 1, black }, .{ 0, 2, white } });
    inline for (.{ "xywh(50% 0 2px 2px)", "rect(auto 4px 2px 2px)", "inset(0 0 50% 50%)" }) |view| {
        try expectPictures(null, ".picture { display: inline-block; vertical-align: top; width: 10px; height: 10px; object-fit: none; object-position: right 1px bottom 2px; object-view-box: " ++ view ++ " }", &.{
            .{ 7, 6, blue }, .{ 8, 7, blue }, .{ 6, 6, white }, .{ 9, 6, white }, .{ 7, 5, white }, .{ 7, 8, white },
        });
    }
    try expectPictures(null, ".picture { display: inline-block; vertical-align: top; object-view-box: inset(50%) }", &.{ .{ 0, 0, red }, .{ 3, 3, black } });
}

test "a body gives the part of a picture that shows, which a sheet's border image keeps" {
    const lower_right: style.Images = .{ .view_box = &.{ .inset = .{ .top = .share(0.5), .left = .share(0.5) } } };
    const line = ".picture { display: inline-block; vertical-align: top";
    try expectPictures(&lower_right, line ++ " }", &.{ .{ 0, 0, black }, .{ 1, 1, black }, .{ 2, 0, black }, .{ 4, 0, white }, .{ 0, 2, white } });
    try expectPictures(&lower_right, line ++ "; border: 1px solid; border-image: linear-gradient(lime, lime) 1 }", &.{ .{ 0, 0, lime }, .{ 1, 1, black }, .{ 2, 2, black }, .{ 3, 3, lime }, .{ 8, 0, white } });
}

test "the shape of an element's corners cuts its picture, and its radii do not cut it again" {
    try expectPictures(null, ".picture { display: inline-block; vertical-align: top; width: 40px; height: 40px; image-rendering: pixelated; border-radius: 20px; corner-shape: superellipse(3) }", &.{ .{ 2, 2, red }, .{ 37, 2, blue }, .{ 0, 0, white } });
}
