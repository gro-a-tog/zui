//! Tests of images made of other images, set by a sheet and read pixel by
//! pixel from the software renderer.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const Ui = @import("../Ui.zig");
const Color = geometry.Color;

const Software = struct {
    pub const Platform = @import("../testing/Platform.zig");
    pub const Renderer = @import("../software/Renderer.zig");
    pub const Text = @import("../testing/Text.zig");
};
const Window = @import("../Window.zig").Window(Software);

const white: Color = .rgb(0xffffff);
const black: Color = .rgb(0x000000);
const red: Color = .rgb(0xff0000);
const lime: Color = .rgb(0x00ff00);
const yellow: Color = .rgb(0xffff00);

/// A view of one element of the class `box`, 80 pixels wide and 40 tall, in
/// the corner of a white page.
const One = struct {
    pub const Props = struct {};

    pub fn render(_: *One, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        ui.close(ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("box")} }));
    }
};

const Drawn = struct {
    window: Window,

    fn init(sheet: []const u8) !Drawn {
        var drawn: Drawn = .{ .window = try .init(testing.allocator, testing.io, One, .{}, .{ .size = .{ .w = 100, .h = 60 }, .sheet = sheet }) };
        errdefer drawn.window.deinit();
        drawn.window.core.scene.background = white;
        try drawn.window.frame();
        return drawn;
    }

    fn deinit(drawn: *Drawn) void {
        drawn.window.deinit();
    }

    fn expect(drawn: *const Drawn, x: usize, y: usize, expected: Color) !void {
        const renderer = &drawn.window.renderer;
        const found = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
        for ([_]u8{ expected.r, expected.g, expected.b }, found[0..3]) |want, got| {
            if (@max(want, got) - @min(want, got) > 1) {
                std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, expected, found });
                return error.TestExpectedEqual;
            }
        }
    }
};

fn expectFill(sheet: []const u8, expected: Color) !void {
    errdefer std.debug.print("the sheet is {s}\n", .{sheet});
    var drawn: Drawn = try .init(sheet);
    defer drawn.deinit();
    try drawn.expect(40, 20, expected);
}

test "a cross-fade adds its images up by their shares, which take what is left when they give none" {
    try expectFill(".box { background-image: cross-fade(20% red, blue) }", .rgb(0x3300cc));
    try expectFill(".box { background-image: cross-fade(red, 80% blue) }", .rgb(0x3300cc));
    try expectFill(".box { background-image: cross-fade(red, image(red), blue, blue) }", .rgb(0x800080));
    // Shares of more than the whole shrink to it, and of less let through
    // what is under the image.
    try expectFill(".box { background-image: cross-fade(100% red, 100% blue) }", .rgb(0x800080));
    try expectFill(".box { background-image: cross-fade(20% red, 20% blue) }", .rgb(0xcc99cc));
    try expectFill(".box { background-image: cross-fade(cross-fade(red, blue) 50%, lime) }", .rgb(0x408040));
}

test "an image whose function is not written as its specification says is ignored" {
    for ([_][]const u8{
        "cross-fade()",                    "cross-fade(120% red, blue)", "cross-fade(50% red 50%)", "cross-fade(50%)",
        "cross-fade(red blue)",            "filter(red, blur(1px))",     "filter(image(red))",      "filter(image(red), none)",
        "filter(image(red), blur(1px) 2)", "image()",                    "image(red, 'a.png')",     "image('a.png' red)",
    }) |value| {
        var buffer: [160]u8 = undefined;
        try expectFill(try std.mem.print(&buffer, ".box {{ background-image: image(lime); background-image: {s} }}", .{value}), lime);
    }
}

test "a filter of an image changes neither the color under it nor the tiles beside it" {
    // A tile 20 pixels wide, whose right half is black and casts a shadow
    // half a tile further, past the tile's edge.
    var drawn: Drawn = try .init(
        \\.box { background: filter(linear-gradient(90deg, transparent 50%, black 50%), drop-shadow(-5px 0 0 red) drop-shadow(10px 0 0 lime)) 0 0 / 20px 100% yellow }
    );
    defer drawn.deinit();
    for ([_]usize{ 0, 20, 60 }) |x| {
        try drawn.expect(x + 2, 20, yellow);
        try drawn.expect(x + 7, 20, red);
        try drawn.expect(x + 15, 20, black);
    }
    try drawn.expect(85, 20, white);

    try expectFill(".box { background: filter(linear-gradient(red, red), invert(1)) 0 0 / 10px 10px yellow }", .rgb(0x00ffff));
    try expectFill(".box { background: filter(linear-gradient(red, red), invert(1)) 0 0 / 10px 10px no-repeat yellow }", yellow);
}

test "a filtered tile is cut by its box's round corners, as one that is not filtered is" {
    var drawn: Drawn = try .init(".box { border-radius: 20px; background-image: filter(linear-gradient(red, red), drop-shadow(1px 1px 0 lime)) }");
    defer drawn.deinit();
    try drawn.expect(1, 1, white);
    try drawn.expect(78, 38, white);
    try drawn.expect(40, 20, red);
    try drawn.expect(20, 2, red);
}

test "a filtered tile in a round box shows nothing past the tile" {
    // The shadow of the first tile falls 6 pixels below it, on the second,
    // which draws nothing in its own first 6.
    var drawn: Drawn = try .init(".box { border-radius: 4px; background: filter(linear-gradient(transparent 50%, red 50%), drop-shadow(0 6px 0 lime)) 0 0 / 80px 20px yellow }");
    defer drawn.deinit();
    for ([_]usize{ 0, 20 }) |y| {
        try drawn.expect(40, y + 3, yellow);
        try drawn.expect(40, y + 8, yellow);
        try drawn.expect(40, y + 15, red);
    }
    // The corners are the box's, and not those of each tile.
    try drawn.expect(0, 19, red);
}

test "an image() shows its color until its picture is ready" {
    try expectFill(".box { background: image('no such file.png', lime) red }", lime);
    try expectFill(".box { background: image('no such file.png') red }", red);
    try expectFill(".box { background: filter(image('no such file.png', lime), invert(1)) }", .rgb(0xff00ff));
}

test "a mask and a border image take the images that a background takes" {
    // Half of the element's red shows, by the share of the mask's one image.
    try expectFill(".box { background: red; mask-image: cross-fade(50% black) }", .rgb(0xff8080));
    var drawn: Drawn = try .init(".box { border: 10px solid; background: white; border-image: filter(linear-gradient(red, red), invert(1)) 1 }");
    defer drawn.deinit();
    try drawn.expect(5, 20, .rgb(0x00ffff));
    try drawn.expect(40, 5, .rgb(0x00ffff));
    try drawn.expect(40, 20, white);
}
