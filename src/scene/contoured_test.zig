//! Tests of elements whose corners a `style.paint.Contour` gives, drawn by
//! the software renderer from a sheet: percentage and two-value radii and
//! `corner-shape`, over the background, the border, the shadows, the
//! outline, what the element clips, and where the pointer finds it.

const std = @import("std");
const testing = std.testing;
const contoured = @import("contoured.zig");
const geometry = @import("../geometry.zig");
const image = @import("../image.zig");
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

/// A picture of the class `picture`, 40 pixels square, in a box of the class
/// `box`, 20 from the top left of the window.
const Framed = struct {
    pub const Props = struct { picture: *const ?image.Handle };

    pub fn render(_: *Framed, ui: *Ui, props: Props) !void {
        const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
        defer ui.close(root);
        const box = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("box")} });
        defer ui.close(box);
        const picture = props.picture.* orelse return;
        _ = ui.image(.{ .handle = picture }, .{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("picture")} }, .{});
    }
};

/// A row of boxes of the class `tab`, 20 pixels high, each as wide as
/// `widths` says.
const Tabs = struct {
    pub const Props = struct { widths: *const [4]f32 };

    const sheet =
        \\.tab { background: lime; border: 2px solid blue; border-shape: shape(from 0 100%, curve to 6px 50% with 6px 100%, curve to 12px 0 with 6px 0, hline to calc(100% - 6px), line to 100% 100%) }
    ;

    pub fn render(_: *Tabs, ui: *Ui, props: Props) !void {
        const row = ui.open(.{ .direction = .row, .width = .fill, .height = .fill, .padding = .all(5) });
        defer ui.close(row);
        for (props.widths, 0..) |width, i| ui.close(ui.open(.{ .id = .index(i), .width = .{ .fixed = width }, .height = .{ .fixed = 20 }, .classes = &.{.fromName("tab")} }));
    }

    fn open(gpa: std.mem.Allocator, widths: *const [4]f32) !Window {
        var window: Window = try .init(gpa, testing.io, Tabs, .{ .widths = widths }, .{ .size = .{ .w = 120, .h = 40 }, .sheet = sheet });
        errdefer window.deinit();
        try window.frame();
        return window;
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
    // One as far in as the border is wide, where a box has a sharp corner.
    try expectPixels(".box { box-sizing: border-box; border: 4px solid red; border-shape: inset(0) inset(0 round 12px); background: blue }", &.{ .{ 0, 0, red }, .{ 6, 6, red }, .{ 14, 14, blue }, .{ 20, 3, red }, .{ 20, 5, blue } });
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
    // An offset past the middle leaves twice the width of the line.
    try expectPixels(".box { outline: 4px solid red; outline-offset: -90px; border-radius: 4px; corner-shape: bevel }", &.{ .{ 16, 16, red }, .{ 23, 23, red }, .{ 15, 20, white }, .{ 24, 20, white }, .{ 20, 15, white } });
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
    try expectPixels(".box { background: blue; border-radius: 50%; transform: rotateY(180deg) }", &.{ .{ 4, 4, white }, .{ 7, 7, blue }, .{ 20, 1, blue } });
    // The notch of the top left turns to the top right.
    try expectPixels(".box { background: blue; border-top-left-radius: 10px; corner-shape: notch; transform: rotateY(180deg) }", &.{ .{ 2, 2, blue }, .{ 32, 7, white }, .{ 28, 7, blue }, .{ 32, 12, blue } });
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

/// A tab with feet that turn out to its panel, 24 across between them.
const tab = "border-shape: path('M 0 40 Q 8 40 8 32 V 8 Q 8 0 16 0 H 24 Q 32 0 32 8 V 32 Q 32 40 40 40 Z') border-box;";
const diamond = "border-shape: polygon(50% 0, 100% 50%, 50% 100%, 0 50%) border-box;";

test "a border shape draws one background and one border along a path (css-borders-4 §border-shape-prop)" {
    // The border is 2 wide, half of it on each side of the path.
    try expectPixels(".box { box-sizing: border-box; border: 2px solid red; background: blue;" ++ tab ++ "}", &.{
        .{ 20, 20, blue },  .{ 6, 20, white }, .{ 7, 20, red },   .{ 8, 20, red },  .{ 9, 20, blue },
        .{ 20, -2, white }, .{ 20, -1, red },  .{ 20, 0, red },   .{ 20, 1, blue }, .{ 8, 0, white },
        .{ 2, 36, white },  .{ 3, 39, red },   .{ 20, 38, blue }, .{ 36, 39, red }, .{ 35, 35, white },
    });
}

test "a border shape of two shapes fills what is between them in the color of the first side with a style" {
    const ring = ".box { box-sizing: border-box; border: 4px solid; background: blue; border-shape: path('M 0 0 H 40 V 40 H 0 Z') border-box path('M 10 10 H 30 V 30 H 10 Z') border-box;";
    try expectPixels(ring ++ "border-color: red lime lime lime }", &.{ .{ 0, 0, red }, .{ 9, 20, red }, .{ 10, 20, blue }, .{ 29, 29, blue }, .{ 30, 29, red }, .{ 20, 39, red } });
    try expectPixels(ring ++ "border-color: red red red lime; border-top-style: none }", &.{ .{ 5, 5, lime }, .{ 20, 20, blue }, .{ 35, 20, lime } });
    // A width of nothing leaves the border between the two.
    try expectPixels(ring ++ "border-width: 0; border-color: red }", &.{ .{ 5, 5, red }, .{ 20, 20, blue } });
    // The holes of an even-odd path are none of the background.
    try expectPixels(".box { background: blue; border-shape: path(evenodd, 'M 0 0 H 40 V 40 H 0 Z M 10 10 H 30 V 30 H 10 Z') }", &.{ .{ 5, 5, blue }, .{ 20, 20, white } });
}

test "shadows, outlines and what an element clips follow a border shape" {
    // A side of the diamond is where x and y are 20 together, so the center
    // of the pixel (6, 9) is 2.8 outside it.
    try expectPixels(".box { box-shadow: 0 0 0 4px red;" ++ diamond ++ "}", &.{ .{ 6, 9, red }, .{ 3, 9, white }, .{ 20, -4, red }, .{ 20, 20, white } });
    try expectPixels(".box { box-shadow: inset 0 0 0 4px red;" ++ diamond ++ "}", &.{ .{ 8, 8, white }, .{ 11, 11, red }, .{ 16, 16, white } });
    try expectPixels(".box { outline: 2px solid red; outline-offset: 2px;" ++ diamond ++ "}", &.{ .{ 6, 9, red }, .{ 8, 10, white }, .{ 3, 9, white } });
    try expectPixels(".box { overflow: hidden;" ++ diamond ++ "} .child { background: blue }", &.{ .{ 20, 20, blue }, .{ 5, 5, white }, .{ 12, 12, blue } });
    // The clip is the border's inner edge, 2 inside the path.
    try expectPixels(".box { box-sizing: border-box; overflow: hidden; border: 4px solid red;" ++ diamond ++ "} .child { background: blue }", &.{ .{ 12, 12, blue }, .{ 10, 10, red } });
    // A margin of the clip moves the box of the shape out.
    try expectPixels(".box { overflow: clip; overflow-clip-margin: 4px;" ++ diamond ++ "} .child { background: blue }", &.{ .{ 7, 10, blue }, .{ 5, 9, white } });
}

test "an outline wider than the corners it goes around leaves no gap at them" {
    for ([_][]const u8{ "solid", "double" }) |line| {
        var buffer: [160]u8 = undefined;
        // The corner of the background ends 2 pixels in from the box's, and
        // the outline starts there.
        const sheet = try std.mem.print(&buffer, ".box {{ border-radius: 8px; background: blue; outline: 18px {s} blue }}", .{line});
        try expectPixels(sheet, &.{ .{ 1, 1, blue }, .{ 38, 1, blue }, .{ 1, 38, blue }, .{ 38, 38, blue }, .{ -2, 20, blue }, .{ -17, -17, white } });
    }
    try expectPixels(".box { border-radius: 10% / 20%; background: blue; outline: 18px solid blue }", &.{ .{ 0, 0, blue }, .{ 39, 39, blue }, .{ -17, 20, blue } });
}

test "the dashes of an outline run along round corners and along a border shape" {
    // Twelve go around either circle, one of them in the middle of the
    // right, and each turns 30 degrees from the next.
    const places = [_]struct { i32, i32, Color }{ .{ 41, 20, red }, .{ 41, 25, white }, .{ 41, 14, white }, .{ 20, 41, red } };
    try expectPixels(".box { outline: 4px dashed red; border-radius: 20px }", &places);
    try expectPixels(".box { outline: 4px dashed red; border-radius: 50% }", &places);
    try expectPixels(".box { outline: 4px dashed red; border-shape: circle(20px) }", &places);
    // Every dash of a diamond's is in the ring that the outline fills.
    try expectPixels(".box { outline: 4px dotted red;" ++ diamond ++ "}", &.{ .{ 12, 12, white }, .{ 3, 8, white } });
}

test "a stroke along any shape is drawn in the style of the relevant side" {
    const folded = "box-sizing: border-box; border-shape: polygon(0 0, 100% 0, 100% 100%, 50% 50%, 0 100%);";
    // The top runs 6 pixels wide from the edge of the box.
    try expectPixels(".box { border: 6px double red; " ++ folded ++ "}", &.{ .{ 20, 1, red }, .{ 20, 3, white }, .{ 20, 5, red }, .{ 20, 8, white }, .{ 1, 12, red }, .{ 3, 12, white }, .{ 5, 12, red } });
    try expectPixels(".box { border: 6px groove green; " ++ folded ++ "}", &.{ .{ 20, 1, .rgb(0x002c00) }, .{ 20, 4, .rgb(0x00d400) }, .{ 38, 12, .rgb(0x002c00) }, .{ 35, 12, .rgb(0x00d400) } });
    try expectPixels(".box { border: 6px outset green; " ++ folded ++ "}", &.{ .{ 20, 3, .rgb(0x00d400) }, .{ 37, 12, .rgb(0x00d400) }, .{ 2, 12, .rgb(0x00d400) } });
    // Between two shapes the border is filled in the color itself.
    try expectPixels(".box { border: 6px outset green; box-sizing: border-box; border-shape: inset(0) circle(12px) }", &.{ .{ 2, 2, .rgb(0x008000) }, .{ 20, 5, .rgb(0x008000) }, .{ 20, 20, white } });
    // Dashes twice as long as they are wide go around, a gap after each.
    var window = try open(testing.allocator, ".box { border: 4px dashed red; " ++ folded ++ "}");
    defer window.deinit();
    var counts: [2]u32 = @splat(0);
    for (24..56) |along| {
        const color = pixel(&window, along, 22);
        counts[@intFromBool(std.meta.eql(color, red))] += 1;
        try testing.expectEqual(white, pixel(&window, along, 26));
    }
    try testing.expect(counts[1] >= 16 and counts[0] >= 8);
}

test "the dashes around round corners go over what is in flow, and stop at twice their width" {
    // The child fills the box and paints after it.
    var window = try open(testing.allocator, ".box { border-radius: 20px; outline: 4px dashed red; outline-offset: -4px } .child { background: blue; border-radius: 20px }");
    defer window.deinit();
    var dashes: u32 = 0;
    var gaps: u32 = 0;
    for (0..64) |i| {
        const angle = std.math.tau * @as(f32, @floatFromInt(i)) / 64;
        const color = pixel(&window, @trunc(40 + 18 * @cos(angle)), @trunc(40 + 18 * @sin(angle)));
        dashes += @intFromBool(std.meta.eql(color, red));
        gaps += @intFromBool(std.meta.eql(color, blue));
    }
    try testing.expect(dashes >= 16 and gaps >= 8);
    const inward = ".box { border-radius: 20px; outline: 4px dashed red; outline-offset: -100px }";
    try expectPixels(inward, &.{ .{ 22, 20, red }, .{ 20, 28, white }, .{ 12, 20, white } });
}

test "a background keeps to its clip inside a border shape, and repeats past the border box" {
    try expectPixels(".box { box-sizing: border-box; padding: 10px; background: blue content-box; border-shape: circle(18px) }", &.{ .{ 20, 20, blue }, .{ 20, 5, white }, .{ 11, 20, blue }, .{ 8, 20, white } });
    var window = try open(testing.allocator, ".box { background: linear-gradient(red, blue); border-shape: circle(26px) }");
    defer window.deinit();
    try testing.expectEqual(pixel(&window, 40, 20 + 36), pixel(&window, 40, 20 - 4));
    try testing.expect(!std.meta.eql(pixel(&window, 40, 20 + 36), pixel(&window, 40, 20 + 4)));
    try testing.expectEqual(white, pixel(&window, 40, 20 - 8));
}

test "a border shape that encloses nothing has no background, and a stroke where it is" {
    try expectPixels(".box { background: blue; border: 8px solid red; box-sizing: border-box; border-shape: circle(0px) }", &.{ .{ 20, 20, red }, .{ 27, 20, white }, .{ 2, 2, white } });
}

test "a transition that a new sheet brings starts from the border shape and the clip path of the sheet before it" {
    var window = try open(testing.allocator, ".box { background: blue; clip-path: polygon(0 0, 50% 0, 50% 100%, 0 100%); border-shape: polygon(0 0, 100% 0, 100% 50%, 0 50%) }");
    defer window.deinit();
    try testing.expectEqual(blue, pixel(&window, 30, 30));
    try testing.expectEqual(white, pixel(&window, 50, 30));
    try testing.expectEqual(white, pixel(&window, 30, 50));
    try window.core.setSheet(".box { background: blue; clip-path: polygon(50% 0, 100% 0, 100% 100%, 50% 100%); border-shape: polygon(0 50%, 100% 50%, 100% 100%, 0 100%); transition: clip-path 100s, border-shape 100s }", null);
    try window.frame();
    try testing.expectEqual(blue, pixel(&window, 30, 30));
    try testing.expectEqual(white, pixel(&window, 50, 30));
    try testing.expectEqual(white, pixel(&window, 30, 50));
    try window.setSheet(".box { background: blue; clip-path: polygon(50% 0, 100% 0, 100% 100%, 50% 100%); border-shape: polygon(0 50%, 100% 50%, 100% 100%, 0 100%) }", null);
    try window.frame();
    try testing.expectEqual(blue, pixel(&window, 50, 50));
    try testing.expectEqual(white, pixel(&window, 30, 50));
    try testing.expectEqual(white, pixel(&window, 50, 30));
}

test "a cell's border shape cuts what its row paints under it" {
    const table = ".root { display: table; padding: 20px } .box { display: table-row; background: blue } .child { display: table-cell; width: 40px; height: 40px;";
    try expectPixels(table ++ "}", &.{ .{ 2, 2, blue }, .{ 20, 20, blue } });
    try expectPixels(table ++ "border-shape: circle(15px) }", &.{ .{ 2, 2, white }, .{ 20, 20, blue } });
    const turned = ".table { transform: rotateY(180deg) } .box { background: blue } .child { border: 4px solid lime; border-shape: circle(15px) }";
    try expectViewPixels(Row, turned, &.{ .{ -2, -2, white }, .{ 7, 7, white }, .{ 20, 5, lime }, .{ 20, 20, blue }, .{ 60, 20, white } });
}

/// Sheets that draw the edges of an element in each way a contour does.
const contoured_sheets = [_][]const u8{
    ".box { " ++ tab ++ " border: 2px solid red; background: blue }",
    ".box { " ++ tab ++ " background: blue; box-shadow: 6px 0 0 2px lime, inset 3px 3px 0 1px red; outline: 2px solid red; outline-offset: 2px }",
    ".box { " ++ tab ++ " background: blue; box-shadow: 0 2px 6px black; overflow: hidden } .child { background: lime; margin-top: 20px }",
    ".box { " ++ diamond ++ " border: 3px dashed red; background: lime }",
    ".box { border: 4px double red; border-shape: circle(18px) circle(10px); background: linear-gradient(blue, lime); overflow: hidden } .child { background: lime; border-radius: 6px }",
    ".box { border: 3px solid red; border-radius: 16px; corner-shape: bevel scoop; background: blue; overflow: hidden } .child { background: lime; border-radius: 12px; corner-shape: notch }",
    ".box { border-radius: 14px; background: blue; outline: 3px dotted red; outline-offset: 3px }",
};

test "a contour cuts in a plane what it cuts outside one" {
    for (contoured_sheets) |sheet| {
        for ([_]struct { []const u8, usize, usize }{
            .{ " .box { transition: all 1s }", 0, 0 },
            .{ " .box { transform: translate(5px, 7px) }", 5, 7 },
            .{ " .root { transform: translate(5px, 7px) }", 5, 7 },
        }) |plane| {
            const more, const right, const down = plane;
            var flat = try open(testing.allocator, sheet);
            defer flat.deinit();
            const text = try std.mem.concat(testing.allocator, u8, &.{ sheet, more });
            defer testing.allocator.free(text);
            var held = try open(testing.allocator, text);
            defer held.deinit();
            for (0..80 - down) |y| {
                for (0..80 - right) |x| {
                    const expected = pixel(&flat, x, y);
                    const actual = pixel(&held, x + right, y + down);
                    if (std.meta.eql(expected, actual)) continue;
                    std.debug.print("{s}\nat {d}, {d}: expected {any}, found {any}\n", .{ text, x, y, expected, actual });
                    return error.TestExpectedEqual;
                }
            }
        }
    }
}

/// A box of the class `box`, 40 pixels square, that holds a child of the
/// class `child` in as many more of its kind as `depth` says.
const Leaf = struct {
    pub const Props = struct { depth: u32 = 0 };

    pub fn render(_: *Leaf, ui: *Ui, props: Props) !void {
        try fill(ui, props.depth);
    }

    fn fill(ui: *Ui, depth: u32) !void {
        const box = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("box")} });
        defer ui.close(box);
        if (depth != 0) return fill(ui, depth - 1);
        ui.close(ui.open(.{ .width = .fill, .height = .fill, .classes = &.{.fromName("child")} }));
    }
};

/// A box of the class `outer`, 40 pixels square, 20 from the top left of the
/// window, around a `Leaf` whose boxes nest `depth` deep.
fn Mounted(comptime depth: u32) type {
    return struct {
        pub const Props = struct {};

        pub fn render(_: *@This(), ui: *Ui, _: Props) !void {
            const root = ui.open(.{ .width = .fill, .height = .fill, .padding = .all(20) });
            defer ui.close(root);
            const outer = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .classes = &.{.fromName("outer")} });
            defer ui.close(outer);
            _ = ui.mount(Leaf, .{ .depth = depth }, .{ .width = .fill, .height = .fill });
        }
    };
}

test "a view in a plane keeps its contours, and what holds it cuts it by its own" {
    const sheet = ".box { background: blue; border-shape: circle(18px); overflow: hidden } .child { background: lime }";
    const turned = sheet ++ " .outer { transform: rotate(90deg); overflow: hidden; border-shape: polygon(0 50%, 50% 0, 50% 100%) }";
    try expectViewPixels(Mounted(0), sheet, &.{ .{ 4, 4, white }, .{ 20, 4, lime }, .{ 20, 36, lime } });
    try expectViewPixels(Mounted(0), turned, &.{ .{ 4, 4, white }, .{ 20, 1, white }, .{ 20, 5, lime }, .{ 20, 18, lime }, .{ 20, 36, white }, .{ 4, 20, white } });
}

test "a backdrop filter in the border shape of a turned box reads what is behind the box" {
    const sheet = ".root { background: red } .box { transform: rotate(90deg); overflow: hidden; border-shape: circle(15px) } .child { backdrop-filter: invert(1) }";
    try expectPixels(sheet, &.{ .{ 20, 20, .rgb(0x00ffff) }, .{ 20, 7, .rgb(0x00ffff) }, .{ 3, 3, red }, .{ 20, 2, red } });
}

test "contours nest in a plane as deep as a program nests them" {
    const sheet = ".box { border-shape: inset(4px) border-box; overflow: hidden } .child { background: lime }";
    for ([_][]const u8{ "", " .outer { transform: rotate(90deg) }" }) |turned| {
        var buffer: [160]u8 = undefined;
        try expectViewPixels(Mounted(24), try std.mem.print(&buffer, "{s}{s}", .{ sheet, turned }), &.{ .{ 2, 2, white }, .{ 5, 5, lime }, .{ 20, 20, lime }, .{ 34, 34, lime }, .{ 37, 37, white } });
    }
}

test "a look recolors a contour in a plane, and a warm frame of it allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try open(failing.allocator(), ".box { background: red; border: 4px solid red; box-sizing: border-box; outline: 2px dashed lime; box-shadow: 0 2px 8px red; transform: rotate(90deg); overflow: hidden;" ++ diamond ++ "} .box:hover { background: blue; border-color: lime }");
    defer window.deinit();
    var before = failing;
    for (0..8) |i| {
        if (i == 4) before = failing;
        try window.dispatch(.{ .pointer_move = .{ .x = if (i % 2 == 0) 40 else 2, .y = 40 } });
        try window.frame();
        try testing.expectEqual(if (i % 2 == 0) blue else red, pixel(&window, 40, 40));
        try testing.expectEqual(if (i % 2 == 0) lime else red, pixel(&window, 30, 30));
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

test "a contour turns and grows with its plane" {
    // A quarter turn of the diamond's left half, whose point stays left of
    // the middle until it turns up.
    const half = "border-shape: polygon(0 50%, 50% 0, 50% 100%) border-box;";
    try expectPixels(".box { " ++ half ++ " background: blue }", &.{ .{ 4, 20, blue }, .{ 20, 4, white }, .{ 36, 20, white }, .{ 19, 4, blue }, .{ 4, 10, white } });
    try expectPixels(".box { " ++ half ++ " background: blue; transform: rotate(90deg) }", &.{ .{ 20, 4, blue }, .{ 20, 36, white }, .{ 4, 20, white }, .{ 10, 4, white }, .{ 36, 18, blue } });
    // Twice as large from its middle, with a border twice as wide.
    try expectPixels(".box { " ++ diamond ++ " border: 4px solid red; background: blue; transform: scale(2) }", &.{ .{ 20, -19, red }, .{ 20, -16, red }, .{ 20, 0, blue }, .{ 0, 20, blue }, .{ -16, 20, red }, .{ -10, -10, white }, .{ 50, 50, white } });
    // A shape that a picture's corner leaves is as sharp: no curve of a
    // radius cuts a notch.
    try expectPixels(".box { border-radius: 10px; corner-shape: notch; background: blue; transform: scale(2) }", &.{ .{ -4, -4, white }, .{ -2, 20, blue }, .{ 2, 2, blue }, .{ 20, -4, blue }, .{ -12, 20, blue } });
}

test "a border shape cuts a picture, its own and one in what it clips" {
    for ([_][]const u8{
        ".picture { border-shape: circle(15px) }",
        ".box { overflow: clip; border-shape: circle(15px) }",
    }) |sheet| {
        var picture: ?image.Handle = null;
        var window: Window = try .init(testing.allocator, testing.io, Framed, .{ .picture = &picture }, .{ .size = .{ .w = 80, .h = 80 }, .sheet = sheet });
        defer window.deinit();
        window.core.scene.background = white;
        const texel = [4]u8{ 0, 0, 0xff, 0xff };
        picture = try window.addImage(.{ .width = 1, .height = 1, .pixels = try testing.allocator.dupe(u8, &texel) });
        window.invalidate();
        try window.frame();
        try testing.expectEqual(blue, pixel(&window, 40, 40));
        try testing.expectEqual(blue, pixel(&window, 40, 27));
        try testing.expectEqual(white, pixel(&window, 28, 28));
        try testing.expectEqual(white, pixel(&window, 40, 23));
    }
}

test "a look recolors an element with a border shape, and the pointer finds only what the shape encloses" {
    var window = try open(testing.allocator, ".box { background: red; border: 4px solid red; box-sizing: border-box;" ++ diamond ++ "} .box:hover { background: blue; border-color: lime }");
    defer window.deinit();
    for ([_]struct { geometry.Point, Color, Color }{
        .{ .{ .x = 40, .y = 40 }, blue, lime },
        // In the box and outside the shape.
        .{ .{ .x = 25, .y = 25 }, red, red },
        // On the half of the border outside the path.
        .{ .{ .x = 29, .y = 29 }, blue, lime },
    }) |case| {
        const point, const background, const border = case;
        try window.dispatch(.{ .pointer_move = point });
        try window.frame();
        try testing.expectEqual(background, pixel(&window, 40, 40));
        try testing.expectEqual(border, pixel(&window, 30, 30));
        try testing.expectEqual(white, pixel(&window, 24, 24));
    }
}

test "a warm frame of an element with a border shape, a blurred shadow and dashes allocates nothing" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var window = try open(failing.allocator(), ".box { background: blue; border: 2px solid red; box-shadow: 0 2px 8px red; outline: 2px dashed lime;" ++ tab ++ "} .box:hover { background: lime }");
    defer window.deinit();
    for (0..4) |i| {
        try window.dispatch(.{ .pointer_move = .{ .x = if (i % 2 == 0) 40 else 2, .y = 40 } });
        try window.frame();
    }
    const before = failing;
    for (0..4) |i| {
        try window.dispatch(.{ .pointer_move = .{ .x = if (i % 2 == 0) 40 else 2, .y = 40 } });
        try window.frame();
    }
    try testing.expectEqual(before.allocations, failing.allocations);
    try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
}

test "tabs of one size share the lines of their edges, and one that grows has its own" {
    var widths: [4]f32 = @splat(20);
    var window = try Tabs.open(testing.allocator, &widths);
    defer window.deinit();
    try expectTraces(&window, 2);
    widths[1] = 25;
    window.invalidate();
    try window.frame();
    try expectTraces(&window, 4);
}

test "a tab that another one moved draws as one drawn there anew does" {
    var widths: [4]f32 = @splat(20);
    var window = try Tabs.open(testing.allocator, &widths);
    defer window.deinit();
    for ([_]f32{ 20.25, 21, 27.7, 20, 13 }) |width| {
        widths[1] = width;
        window.invalidate();
        try window.frame();
        var anew = try Tabs.open(testing.allocator, &widths);
        defer anew.deinit();
        try testing.expectEqualSlices(u8, anew.renderer.pixels(), window.renderer.pixels());
    }
}

test "a warm frame of border shapes allocates nothing, whichever of them moves" {
    var failing: testing.FailingAllocator = .init(testing.allocator, .{});
    var widths: [4]f32 = .{ 20, 22, 24, 26 };
    var window = try Tabs.open(failing.allocator(), &widths);
    defer window.deinit();
    // The cascade takes a second frame to grow its lists.
    window.invalidate();
    try window.frame();
    for (0..4) |i| {
        widths[i] += 1;
        const before = failing;
        window.invalidate();
        try window.frame();
        try testing.expectEqual(before.allocations, failing.allocations);
        try testing.expectEqual(before.allocated_bytes, failing.allocated_bytes);
    }
}

test "an edge is taken over from the paint before while its figure holds the same, and traced again once it does not" {
    const Command = @import("../style/shape.zig").Shape.Command;
    const Figure = @import("../style/figure.zig").Figure;
    const gpa = testing.allocator;
    var commands = [_]Command{ .{ .move = .top_left }, .{ .line = .{ .x = .share(1), .y = .{} } }, .{ .line = .center } };
    const figure: Figure = .of(.{ .path = .{ .commands = &commands } }, .{ .w = 40, .h = 40 });
    var traces: contoured.Traces = .{};
    defer traces.deinit(gpa);
    const first = (try traces.take(gpa, &figure, .{ .edge = 1 }, 1)).*;
    _ = try traces.take(gpa, &figure, .{ .edge = 1 }, 1);
    try testing.expectEqual(1, traces.traced.items.len);
    _ = try traces.take(gpa, &figure, .{ .edge = 2 }, 1);
    _ = try traces.take(gpa, &figure, .{ .edge = 1 }, 2);
    try testing.expectEqual(3, traces.traced.items.len);

    // A mark on a line shows which paint it is from.
    traces.points.items[first.outline.first] = .{ 123, 456 };
    traces.clearRetainingCapacity();
    // A paint may be cleared twice before it draws.
    traces.clearRetainingCapacity();
    const kept = (try traces.take(gpa, &figure, .{ .edge = 1 }, 1)).*;
    try testing.expectEqual([2]f32{ 123, 456 }, traces.points.items[kept.outline.first]);
    try testing.expectEqual(first.rect, kept.rect);

    // A motion writes the next shape where the last one was.
    traces.clearRetainingCapacity();
    commands[2] = .{ .line = .{ .x = .share(0.5), .y = .share(1) } };
    const changed = (try traces.take(gpa, &figure, .{ .edge = 1 }, 1)).*;
    try testing.expect(traces.points.items[changed.outline.first][0] != 123);
    try testing.expect(changed.stamp != first.stamp and changed.rect.h > first.rect.h);
}

/// Fails unless the one segment that traced the edges of figures traced
/// `count`, for the background and the border of each tab, and keeps the
/// lines of each once.
fn expectTraces(window: *const Window, count: usize) !void {
    const traces = for (window.core.scene.contours.items) |*traces| {
        if (traces.traced.items.len != 0) break traces;
    } else return error.TestUnexpectedResult;
    try testing.expectEqual(count, traces.traced.items.len);
    try testing.expectEqual(2 * 4, traces.shapes.items.len);
    var lines: usize = 0;
    for (traces.traced.items) |*traced| lines += traced.outline.len;
    try testing.expectEqual(2 * lines, traces.points.items.len);
}

test "an inset shadow of a box with a contour ends at its straight sides" {
    for ([_][]const u8{ "border-radius: 12px; corner-shape: squircle", "border-radius: 50% 10%", "border-shape: inset(0 round 12px)", "border-shape: circle(20px)" }) |shape| {
        var buffer: [256]u8 = undefined;
        for ([_][]const u8{ "0 0 4px", "3px 3px 0" }) |cast| {
            const sheet = try std.mem.print(&buffer, ".box {{ background: lime; box-shadow: inset {s} red; {s} }}", .{ cast, shape });
            try expectPixels(sheet, &.{ .{ 20, -1, white }, .{ 20, 40, white }, .{ -1, 20, white }, .{ 40, 20, white }, .{ 20, 20, lime } });
        }
    }
}
