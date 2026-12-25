//! Tests of elements whose corners a `style.paint.Contour` gives, drawn by
//! the software renderer from a sheet: percentage and two-value radii and
//! `corner-shape`, over the background, the border, the shadows, the
//! outline, what the element clips, and where the pointer finds it.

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
const red: Color = .rgb(0xff0000);
const blue: Color = .rgb(0x0000ff);
const lime: Color = .rgb(0x00ff00);

/// A box of the class `box`, 40 pixels square, 20 from the top left of the
/// window, around a child of the class `child` that fills it.
const Page = struct {
    pub const Props = struct {};

    pub fn render(_: *Page, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20), .classes = &.{.fromName("root")} });
        defer ui.close(root);
        const box = ui.open(.{ .id = .named("box"), .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("box")} });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("child")} }));
    }
};

/// A table of the class `table` with a row of the class `box`, whose one
/// cell, of the class `child`, is 40 pixels square, 20 from the top left of
/// the window.
const Row = struct {
    pub const Props = struct {};

    pub fn render(_: *Row, ui: *Ui, _: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(root);
        const table = ui.open(.{ .display = .table, .classes = &.{.fromName("table")} });
        defer ui.close(table);
        const row = ui.open(.{ .id = .named("row"), .display = .table_row, .classes = &.{.fromName("box")} });
        defer ui.close(row);
        ui.close(ui.open(.{ .display = .table_cell, .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("child")} }));
    }
};

fn open(gpa: std.mem.Allocator, sheet: []const u8) !Window {
    return openView(Page, gpa, sheet);
}

fn openView(comptime View: type, gpa: std.mem.Allocator, sheet: []const u8) !Window {
    var window: Window = try .init(gpa, testing.io, View, .{}, .{ .size = .{ .w = 80, .h = 80 }, .sheet = sheet });
    errdefer window.deinit();
    window.core.scene.background = white;
    try window.frame();
    return window;
}

fn pixel(window: *const Window, x: usize, y: usize) Color {
    const renderer = &window.renderer;
    const bytes = renderer.pixels()[(y * renderer.size[0] + x) * 4 ..][0..4];
    return .{ .r = bytes[0], .g = bytes[1], .b = bytes[2], .a = bytes[3] };
}

/// Draws `sheet` and compares the pixel at each place, from the top left
/// of the box.
fn expectPixels(sheet: []const u8, expected: []const Place) !void {
    return expectViewPixels(Page, sheet, expected);
}

const Place = struct { i32, i32, Color };

fn expectViewPixels(comptime View: type, sheet: []const u8, expected: []const Place) !void {
    var window = try openView(View, testing.allocator, sheet);
    defer window.deinit();
    for (expected) |place| {
        const x, const y, const color = place;
        const actual = pixel(&window, @intCast(20 + x), @intCast(20 + y));
        if (std.meta.eql(color, actual)) continue;
        std.debug.print("{s}\nat {d}, {d}: expected {any}, found {any}\n", .{ sheet, x, y, color, actual });
        return error.TestExpectedEqual;
    }
}

test "a percentage radius rounds a box by its size, and two radii by an ellipse" {
    // 50% of a square is a circle: 5 pixels in from the corner is outside,
    // 7 is inside.
    try expectPixels(".box { background: blue; border-radius: 50% }", &.{ .{ 4, 4, white }, .{ 7, 7, blue }, .{ 35, 4, white }, .{ 20, 1, blue } });
    // Across and down apart: the curve of the top left is 20 by 4.
    try expectPixels(".box { background: blue; border-top-left-radius: 50% 10% }", &.{ .{ 1, 1, white }, .{ 10, 1, blue }, .{ 1, 5, blue }, .{ 39, 0, blue } });
    try expectPixels(".box { background: blue; border-radius: 20px / 4px }", &.{ .{ 1, 1, white }, .{ 10, 1, blue }, .{ 38, 38, white }, .{ 1, 5, blue } });
}

test "a background clipped to the area of a border shape reaches as far as the shape, out of the box too" {
    // The ring lies between 28 and 10 pixels from the middle, and the box
    // ends at 20.
    try expectPixels(".box { border: 4px solid transparent; border-shape: circle(28px) circle(10px); background: linear-gradient(blue, blue) border-area }", &.{ .{ 20, -6, blue }, .{ 20, -10, white }, .{ 20, 20, white }, .{ 20, 2, blue }, .{ 46, 20, blue } });
}

test "two border shapes of any kind hold the border between them, and the inner one what the element clips" {
    // A circle of 18 around a square of 16, whose corners a circle inside
    // the border by its widths would not have.
    const rounded = ".box { box-sizing: border-box; border: 2px solid red; border-shape: circle(18px) inset(10px); background: blue; overflow: hidden }";
    try expectPixels(rounded ++ " .child { background: lime }", &.{ .{ 20, 3, red }, .{ 8, 20, red }, .{ 20, 9, red }, .{ 11, 11, red }, .{ 12, 12, lime }, .{ 27, 27, lime }, .{ 31, 31, red }, .{ 3, 3, white } });
    // A sharp square around a rounded one.
    try expectPixels(".box { box-sizing: border-box; border: 4px solid red; border-shape: inset(0) inset(4px round 12px); background: blue }", &.{ .{ 0, 0, red }, .{ 6, 6, red }, .{ 14, 14, blue }, .{ 20, 5, red }, .{ 20, 9, blue } });
}

test "a border shape draws its border as the first of its sides that has a style" {
    // The top has none, so the left is next, before the bottom and the right.
    const sided = ".box { box-sizing: border-box; border: 6px solid red; border-top-style: none; border-left-color: lime; border-shape: circle(14px) }";
    try expectPixels(sided, &.{ .{ 20, 5, lime }, .{ 34, 20, lime }, .{ 20, 34, lime }, .{ 5, 20, lime }, .{ 20, 20, white } });
    // It sinks in one shade all around, whether or not the shape is that of
    // a rounded box.
    const sunk: Color = .rgb(0x002c00);
    for ([_][]const u8{ "circle(50%)", "circle(14px)" }) |shape| {
        var buffer: [128]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".box {{ box-sizing: border-box; border: 6px inset green; border-shape: {s} }}", .{shape});
        const edge: i32 = if (shape.len == "circle(50%)".len) 3 else 6;
        try expectPixels(sheet, &.{ .{ 20, edge, sunk }, .{ 39 - edge, 20, sunk }, .{ 20, 39 - edge, sunk }, .{ edge, 20, sunk } });
    }
}

test "the background ends at the edge of a border shape, and one without an area has none" {
    // The gradient's own box is the border box, and the shape's sides cut it.
    try expectPixels(".box { border-shape: inset(10px); background: linear-gradient(blue, blue) }", &.{ .{ 5, 20, white }, .{ 20, 5, white }, .{ 11, 11, blue }, .{ 28, 28, blue }, .{ 35, 20, white } });
    for ([_][]const u8{ "inset(20px)", "circle(0)", "inset(0) circle(0)" }) |shape| {
        var buffer: [128]u8 = undefined;
        const sheet = try std.mem.print(&buffer, ".box {{ border: 4px solid transparent; border-shape: {s}; background: blue }}", .{shape});
        try expectPixels(sheet, &.{ .{ 5, 5, white }, .{ 20, 20, white }, .{ 24, 24, white } });
    }
}

test "a look recolors the shaded side of a border shape" {
    var window = try open(testing.allocator,
        \\.box { background: white; border: 6px inset green; box-sizing: border-box; border-shape: circle(50%) }
        \\.box:hover { border-color: rgb(0 0 128) }
    );
    defer window.deinit();
    try testing.expectEqual(Color.rgb(0x002c00), pixel(&window, 40, 23));
    try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 40 } });
    try window.frame();
    try testing.expectEqual(Color.rgb(0x00002c), pixel(&window, 40, 23));
    try testing.expectEqual(Color.rgb(0x00002c), pixel(&window, 40, 57));
}

test "each corner shape cuts the background, and the border follows it" {
    try expectPixels(".box { background: blue; border-radius: 10px; corner-shape: notch }", &.{ .{ 9, 9, white }, .{ 10, 9, blue }, .{ 9, 10, blue }, .{ 30, 9, white }, .{ 29, 9, blue } });
    try expectPixels(".box { background: blue; border-radius: 10px; corner-shape: bevel }", &.{ .{ 3, 3, white }, .{ 6, 6, blue }, .{ 0, 10, blue } });
    try expectPixels(".box { background: blue; border-radius: 10px; corner-shape: scoop }", &.{ .{ 5, 5, white }, .{ 9, 9, blue }, .{ 0, 11, blue } });
    try expectPixels(".box { background: blue; border-radius: 10px; corner-shape: square }", &.{ .{ 0, 0, blue }, .{ 39, 39, blue } });
    // The inner edge of a notch is as far from it as the border is wide.
    const bordered = ".box { box-sizing: border-box; background: blue; border: 4px solid red; border-radius: 10px; corner-shape: notch }";
    try expectPixels(bordered, &.{ .{ 9, 9, white }, .{ 12, 12, red }, .{ 14, 14, blue }, .{ 20, 2, red }, .{ 12, 5, red }, .{ 20, 5, blue } });
    try expectPixels(".box { box-sizing: border-box; border: 4px solid; border-color: red lime; border-radius: 10px; corner-shape: bevel }", &.{ .{ 20, 1, red }, .{ 38, 20, lime }, .{ 1, 1, white }, .{ 20, 20, white } });
}

test "shadows, an outline and a clip follow the corners" {
    // The shadow is drawn beside the box and not under it.
    try expectPixels(".box { box-shadow: 0 0 0 4px red; border-radius: 10px; corner-shape: notch }", &.{ .{ 20, -2, red }, .{ 20, 2, white }, .{ 7, 7, red }, .{ 4, 4, white } });
    try expectPixels(".box { box-shadow: inset 0 0 0 4px red; border-radius: 10px; corner-shape: notch }", &.{ .{ 20, 2, red }, .{ 20, 6, white }, .{ 12, 12, red }, .{ 9, 9, white } });
    try expectPixels(".box { outline: 2px solid red; border-radius: 10px; corner-shape: notch }", &.{ .{ 20, -1, red }, .{ 9, 9, red }, .{ 5, 5, white }, .{ 20, 1, white } });
    const clipped = ".box { overflow: hidden; border-radius: 10px; corner-shape: notch } .child { background: blue }";
    try expectPixels(clipped, &.{ .{ 9, 9, white }, .{ 10, 9, blue }, .{ 20, 20, blue } });
}

test "a blurred shadow keeps its color up to the window's edge that cuts it" {
    var window = try open(testing.allocator, ".box { corner-shape: bevel; border-radius: 4px; margin-left: -30px; box-shadow: 0 0 4px black }");
    defer window.deinit();
    // The box runs from 10 left of the window to 30, and a pixel under it
    // the shadow is as dark along the window's edge as in the middle.
    const middle = pixel(&window, 10, 61);
    try testing.expect(middle.r > 180 and middle.r < 220);
    try testing.expectEqual(middle, pixel(&window, 0, 61));
}

test "a contour cuts beside and around an element with a plane of its own" {
    // The child turns by half about its middle, which leaves it where it is.
    const turned = ".child { background: lime; transform: rotateY(180deg) }";
    try expectPixels(".box { background: blue; border-radius: 10px; corner-shape: notch; overflow: hidden }" ++ turned, &.{ .{ 9, 9, white }, .{ 11, 11, lime }, .{ 30, 9, white }, .{ 28, 11, lime } });
    // An element in a plane has the round corners nearest to its own.
    try expectPixels(".box { background: blue; border-radius: 50%; transform: rotateY(180deg) }", &.{ .{ 4, 4, white }, .{ 7, 7, blue }, .{ 20, 1, blue } });
}

test "the background of a row is cut to the contour of each cell (css-backgrounds-3 §corner-clipping)" {
    // The circle is as wide as the padding box, 4 pixels inside the cell.
    const cell = ".child { box-sizing: border-box; padding: 0; border: 4px solid transparent; border-shape: circle(50%) padding-box }";
    const circle: []const Place = &.{ .{ 7, 7, white }, .{ 20, 2, white }, .{ 20, 6, blue }, .{ 12, 12, blue }, .{ 33, 33, white } };
    try expectViewPixels(Row, cell ++ ".box { background: blue }", circle);
    try expectViewPixels(Row, cell ++ ".box { background: linear-gradient(blue, blue) }", circle);
    try expectViewPixels(Row, cell ++ ".box { background: linear-gradient(blue, blue) fixed }", circle);
    try expectViewPixels(Row, ".child { border-radius: 10px; corner-shape: notch } .box { background: blue }", &.{ .{ 9, 9, white }, .{ 11, 11, blue }, .{ 30, 9, white }, .{ 20, 1, blue } });
}

test "a path whose numbers are as large and as small as they come clips and offsets, and stops nothing" {
    // One of these overflows once it is placed, so that only its running to
    // the end counts.
    for ([_][]const u8{
        "M-3e38 -3e38 H3e38 V3e38 H-3e38 z",
        "M1e-40 1e-40 L1e-40 1e-45 L-1e-40 0 z",
        "M3e38 0 C-3e38 3e38 3e38 -3e38 0 0 A3e38 1e-40 7 1 1 3e38 3e38 Q3e38 3e38 -3e38 0",
        "M0 0 A1e-40 1e-40 0 0 1 40 40 A3e38 3e38 0 1 0 0 40 z",
    }) |data| {
        for ([_][]const u8{ "clip-path", "offset-path", "border-shape" }) |property| {
            var buffer: [256]u8 = undefined;
            const sheet = try std.mem.print(&buffer, ".box {{ background: blue; {s}: path('{s}'); offset-distance: 50% }}", .{ property, data });
            var window = try open(testing.allocator, sheet);
            defer window.deinit();
            try window.dispatch(.{ .pointer_move = .{ .x = 25, .y = 25 } });
            try window.frame();
        }
    }
    try expectPixels(".box { background: blue; clip-path: path('M-1e6 -1e6 H1e6 V20 H-1e6 z') }", &.{ .{ 1, 1, blue }, .{ 39, 18, blue }, .{ 20, 22, white } });
}

test "a look recolors the background of a row under a cell with a contour" {
    var window = try openView(Row, testing.allocator, ".child { border-radius: 10px; corner-shape: notch } .box { background: blue } .box:hover { background: red }");
    defer window.deinit();
    try testing.expectEqual(blue, pixel(&window, 40, 40));
    try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 40 } });
    try window.frame();
    try testing.expectEqual(red, pixel(&window, 40, 40));
    try testing.expectEqual(white, pixel(&window, 25, 25));
}

test "a contour cuts its own element and nothing after it in a square clip around both" {
    const sheet = ".root { overflow: hidden } .box { background: blue; border-radius: 20px; corner-shape: bevel } .child { position: relative; left: 45px; background: lime }";
    try expectPixels(sheet, &.{ .{ 2, 2, white }, .{ 20, 20, blue }, .{ 50, 2, lime }, .{ 50, 20, lime } });
}

test "a radius that is more than one length inherits, goes through var(), and gives a corner back" {
    try expectPixels(".box { border-radius: 50% } .child { background: blue; border-radius: inherit }", &.{ .{ 4, 4, white }, .{ 7, 7, blue } });
    try expectPixels(".root { --r: 50% } .box { background: blue; border-radius: var(--r) }", &.{ .{ 4, 4, white }, .{ 7, 7, blue } });
    try expectPixels(".box { background: blue; border-radius: 50%; border-top-left-radius: 0 }", &.{ .{ 0, 0, blue }, .{ 35, 4, white } });
    try expectPixels("@layer { .box { border-radius: 50% } } .box { background: blue; border-radius: 4px; border-radius: revert-layer }", &.{ .{ 4, 4, white }, .{ 7, 7, blue } });
}

test "a shadow and an outline that name no color take the element's" {
    try expectPixels(".box { color: blue; box-shadow: 0 0 0 4px }", &.{.{ 20, -2, blue }});
    try expectPixels(".root { color: lime } .box { outline: 4px solid }", &.{.{ 20, -2, lime }});
}

test "a look recolors the parts of an element with a contour and keeps its corners" {
    var window = try open(testing.allocator,
        \\.box { background: red; border: 4px solid red; box-sizing: border-box; border-radius: 10px; corner-shape: notch }
        \\.box:hover { background: blue; border-color: lime }
    );
    defer window.deinit();
    try testing.expectEqual(red, pixel(&window, 40, 40));
    try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 40 } });
    try window.frame();
    try testing.expectEqual(blue, pixel(&window, 40, 40));
    try testing.expectEqual(lime, pixel(&window, 40, 22));
    try testing.expectEqual(white, pixel(&window, 25, 25));
}

test "the pointer finds what a contour lets through and nothing it cuts away" {
    var window = try open(testing.allocator, ".box { overflow: hidden; border-radius: 10px; corner-shape: notch } .child { background: blue } .child:hover { background: red }");
    defer window.deinit();
    try window.dispatch(.{ .pointer_move = .{ .x = 25, .y = 25 } });
    try window.frame();
    try testing.expectEqual(blue, pixel(&window, 40, 40));
    try window.dispatch(.{ .pointer_move = .{ .x = 40, .y = 40 } });
    try window.frame();
    try testing.expectEqual(red, pixel(&window, 40, 40));
}

test "a warm frame of an element with a contour and a blurred shadow allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try open(failing.allocator(), ".box { background: blue; border: 2px solid red; border-radius: 30% / 20%; corner-shape: squircle; box-shadow: 0 2px 6px red }");
    defer window.deinit();
    for (0..4) |turn| {
        const before = failing;
        window.invalidate();
        try window.frame();
        if (turn == 0) continue;
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}
