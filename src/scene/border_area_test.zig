//! Tests of a background clipped to the area its border paints
//! (css-backgrounds-4 §background-clip `border-area`): the layer and the color
//! show where the border's widths and styles draw, and with `text`, inside the
//! glyphs too. The testing text stack draws each glyph as a solid box half the
//! font size wide and three quarters of it tall, standing on the baseline.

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
const blue: Color = .rgb(0x0000ff);
const green: Color = .rgb(0x008000);

/// One element of class `ringed`, 60 by 40 at the window's corner, that
/// holds the text "A".
const Ringed = struct {
    pub const Props = struct {};

    pub fn render(_: *Ringed, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill });
        defer ui.close(root);
        const box = ui.open(.{ .classes = &.{.named("ringed")} });
        defer ui.close(box);
        ui.write("A", .{});
    }
};

fn expectPixel(window: *Window, x: usize, y: usize, expected: Color) !void {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    const actual: [4]u8 = bytes.*;
    const wanted: [4]u8 = .{ expected.r, expected.g, expected.b, expected.a };
    for (wanted, actual) |want, got| {
        if (@max(want, got) - @min(want, got) > 2) {
            std.debug.print("at {d}, {d}: expected {any}, found {any}\n", .{ x, y, wanted, actual });
            return error.TestExpectedEqual;
        }
    }
}

fn open(sheet: [:0]const u8) !Window {
    var window: Window = try .init(testing.allocator, testing.io, Ringed, .{}, .{ .size = .{ .w = 80, .h = 60 }, .sheet = sheet });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

test "a layer clipped to the border's area shows under a transparent border and not inside it" {
    var window = try open(
        \\.ringed { box-sizing: border-box; width: 60px; height: 40px; border: 10px solid transparent; color: transparent;
        \\  background-image: linear-gradient(#0000ff, #0000ff); background-clip: border-area; }
    );
    defer window.deinit();
    try expectPixel(&window, 30, 5, blue);
    try expectPixel(&window, 55, 20, blue);
    try expectPixel(&window, 30, 35, blue);
    try expectPixel(&window, 5, 20, blue);
    try expectPixel(&window, 30, 20, white);
    try expectPixel(&window, 70, 20, white);
}

test "the background color is clipped to the border's area with its bottom layer" {
    var window = try open(
        \\.ringed { box-sizing: border-box; width: 60px; height: 40px; border: 10px solid transparent; color: transparent;
        \\  background-color: #008000; background-clip: border-area; }
    );
    defer window.deinit();
    try expectPixel(&window, 30, 5, green);
    try expectPixel(&window, 30, 20, white);
}

test "the sides beside a side with no style end square" {
    var window = try open(
        \\.ringed { box-sizing: border-box; width: 60px; height: 40px; border: 10px solid #0000ff; border-right-style: none; color: transparent; }
    );
    defer window.deinit();
    // Under the diagonal a miter with a right side 10 wide would cut, at
    // the end of the top side and at the end of the bottom one.
    try expectPixel(&window, 58, 8, blue);
    try expectPixel(&window, 58, 31, blue);
    try expectPixel(&window, 58, 20, white);
}

test "a double border's area is its two lines, and a side with no style has none" {
    var window = try open(
        \\.ringed { box-sizing: border-box; width: 60px; height: 40px; border: 9px double transparent; border-right-style: none; color: transparent;
        \\  background: #0000ff border-area; }
    );
    defer window.deinit();
    try expectPixel(&window, 30, 1, blue);
    try expectPixel(&window, 30, 4, white);
    try expectPixel(&window, 30, 7, blue);
    // The right side has no border, so the padding box reaches the edge.
    try expectPixel(&window, 58, 20, white);
}

test "a layer clipped to the area of a round border covers as much of each pixel as the border does" {
    const plain = ".ringed { box-sizing: border-box; width: 60px; height: 40px; border-radius: 20px; color: transparent; border: 10px dotted ";
    var bordered = try open(plain ++ "#0000ff }");
    defer bordered.deinit();
    var layered = try open(plain ++ "transparent; background: #0000ff border-area }");
    defer layered.deinit();
    for (bordered.renderer.pixels(), layered.renderer.pixels()) |expected, actual| try testing.expectApproxEqAbs(@as(f32, @floatFromInt(expected)), @as(f32, @floatFromInt(actual)), 2);
}

test "layers clipped to the border's area mix with each other and with the color under them" {
    for ([_]struct { []const u8, Color, Color }{
        // Green lightens the blue to cyan, both in the border alone.
        .{ "background-clip: border-area; background-image: linear-gradient(#00ff00, #00ff00); background-color: #0000ff; background-blend-mode: lighten", .rgb(0x00ffff), white },
        // Blue lightens the color under it to cyan in the whole box, and
        // green in the border takes itself away from that.
        .{ "background-clip: border-area, border-box; background-image: linear-gradient(#00ff00, #00ff00), linear-gradient(#0000ff, #0000ff); background-color: #00ff00; background-blend-mode: difference, lighten", blue, .rgb(0x00ffff) },
        // Blue lightens the yellow to white in the border, which green in
        // the whole box turns to magenta there.
        .{ "background-clip: border-box, border-area; background-image: linear-gradient(#00ff00, #00ff00), linear-gradient(#0000ff, #0000ff); background-color: #ffff00; background-blend-mode: difference, lighten", .rgb(0xff00ff), .rgb(0x00ff00) },
    }) |case| {
        const sheet = try std.mem.concatWithSentinel(testing.allocator, u8, &.{ ".ringed { box-sizing: border-box; width: 60px; height: 40px; border: 10px solid transparent; color: transparent; ", case[0], " }" }, 0);
        defer testing.allocator.free(sheet);
        var window = try open(sheet);
        defer window.deinit();
        errdefer std.log.err("{s}", .{case[0]});
        try expectPixel(&window, 30, 5, case[1]);
        try expectPixel(&window, 40, 25, case[2]);
    }
}

test "a layer clipped to the border's area and the text shows in both" {
    var window = try open(
        \\.ringed { box-sizing: border-box; width: 60px; height: 40px; border: 10px solid transparent; color: transparent; font-size: 16px;
        \\  background: linear-gradient(#0000ff, #0000ff) border-area text; }
    );
    defer window.deinit();
    try expectPixel(&window, 30, 5, blue);
    // The glyph of "A" is 8 by 12 from the content box's corner.
    try expectPixel(&window, 14, 16, blue);
    try expectPixel(&window, 40, 20, white);
}
