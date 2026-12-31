//! Tests of where a scroll puts sticky elements (css-position-3 §3.4).

const std = @import("std");
const testing = std.testing;
const examples = @import("../css/cascade/examples.zig");
const layout_position = @import("position.zig");
const geometry = @import("../geometry.zig");
const Core = @import("../Window.zig");
const Color = geometry.Color;
const TestWindow = @import("../testing.zig").Window;
const Element = examples.Element;

fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

fn line(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children, .is_paragraph = true };
}

/// A scroll container of 100 by 100 with a red and a blue element in it that
/// stick to its top, which other rules move.
const scroller =
    \\.port { display: block; box-sizing: content-box; overflow: auto; width: 100px; height: 100px }
    \\.red, .blue { display: block; position: sticky; top: 0; height: 20px }
    \\.red { background-color: #f00 } .blue { background-color: #00f }
    \\.space, .long { display: block; height: 80px } .long { height: 300px }
    \\
;

/// Expects that the red and the blue element of `page` are drawn that far
/// below the top of the scroll container, whose content `scrolled` pixels are
/// above, both where a scroll moves what is painted and where a paint draws it.
fn expectDrawn(page: *const Element, rest: []const u8, scrolled: f32, red: f32, blue: ?f32) !void {
    const sheet = try std.mem.concat(testing.allocator, u8, &.{ scroller, rest });
    defer testing.allocator.free(sheet);
    var window = try examples.open(page, sheet);
    defer window.deinit();
    for (0..2) |i| {
        if (i == 0) _ = window.core.scrollTo(Core.root, 0, .{ .y = scrolled }) else window.core.invalidate(Core.root);
        try window.frame();
        errdefer std.debug.print("{s}\n", .{if (i == 0) "by a scroll" else "by a paint"});
        try testing.expectEqual(red, try topOf(&window, .rgb(0xff0000)));
        if (blue) |y| try testing.expectEqual(y, try topOf(&window, .rgb(0x0000ff)));
    }
}

/// Where the first box of `color` in `window` is drawn, down.
fn topOf(window: *const TestWindow, color: Color) !f32 {
    const placed = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    for (placed) |drawn| if (std.meta.eql(drawn.record.color, color)) return drawn.record.rect.y;
    return error.NotDrawn;
}

const red_box = box("red", &.{});
const long = box("long", &.{});

test "a sticky element stays inside the padding of its scroll container, of which a percent leaves it out" {
    const page = box("port", &.{ box("space", &.{}), red_box, long });
    try expectDrawn(&page, ".port { padding: 20px }", 90, 20, null);
    try expectDrawn(&page, ".port { padding: 20px } .red { top: 10% }", 90, 30, null);
    try expectDrawn(&page, ".port { padding: 20px; border: 5px solid } .red { top: 50% }", 90, 75, null);
    try expectDrawn(&page, ".port { padding: 20px } .space { height: 200px } .red { top: auto; bottom: 0 }", 10, 100, null);
}

test "a sticky element ends before the padding at the end of its scroll container" {
    const page = box("port", &.{ red_box, box("far", &.{}) });
    // The content is 500 long by a box out of flow, which has no padding after it.
    try expectDrawn(&page, ".port { padding: 10px; position: relative } .red { height: 150px } .far { position: absolute; top: 480px; width: 5px; height: 20px }", 380, -40, null);
}

test "a sticky element in another one stays where it is as the outer one moves" {
    const page = box("port", &.{ box("space", &.{}), box("red", &.{ box("space", &.{}), box("blue", &.{}) }), long });
    const rest = ".red { height: 60px } .red > .space { height: 30px } ";
    try expectDrawn(&page, rest, 100, 0, 30);
    try expectDrawn(&page, rest ++ ".red { top: -40px }", 200, -40, 0);
    try expectDrawn(&page, rest ++ ".red { top: 20px } .blue { top: 60px }", 100, 20, 60);
    // One that sticks to nothing takes it along no further.
    try expectDrawn(&page, rest ++ ".red { top: auto }", 100, -20, 10);
}

test "a sticky row or cell may leave its row and its group, and stays in its table" {
    const page = box("port", &.{ box("table", &.{
        box("group", &.{ box("row", &.{ box("red", &.{}), box("cell", &.{}) }), box("row", &.{box("cell", &.{})}) }),
        box("group", &.{ box("blue", &.{box("cell", &.{})}), box("row", &.{box("cell", &.{})}) }),
    }), long });
    const rest = ".table { display: table } .group { display: table-row-group } .row, .blue { display: table-row } .cell, .red { display: table-cell; width: 20px; height: 40px } ";
    // The rows are 40 high, and the table 160.
    try expectDrawn(&page, rest, 90, 0, 0);
    try expectDrawn(&page, rest ++ ".blue { top: 30px }", 130, -10, -10);
}

test "a sticky cell in a sticky row of a sticky group stays in the table, however far each has moved" {
    const row = comptime box("row", &.{box("cell", &.{})});
    const body = comptime box("group", &.{ row, row, row });
    const page = comptime box("port", &.{box("contents", &.{ box("space", &.{}), box("table", &.{ box("head", &.{box("top", &.{box("red", &.{})})}), body }) })});
    const rest = ".contents { display: block; height: 700px } .table { display: table; border-collapse: collapse } .head { display: table-header-group } .group { display: table-row-group } .row, .top { display: table-row } .cell, .red { display: table-cell; width: 50px; height: 50px } .head, .top, .red { position: sticky; top: 25px } ";
    // The rows are 50 high, and the table goes from 80 to 280.
    inline for (.{ "", ".top { position: static }", ".head { position: static }" }) |other| {
        errdefer std.log.err("{s}", .{other});
        try expectDrawn(&page, rest ++ other, 30, 50, null);
        try expectDrawn(&page, rest ++ other, 105, 25, null);
        try expectDrawn(&page, rest ++ other, 230, 0, null);
        try expectDrawn(&page, rest ++ other, 250, -20, null);
    }
}

test "a sticky inline box is held by the block around its paragraph" {
    const words: Element = comptime .{ .box = .{ .id = .named("red"), .classes = examples.classes(&.{"red"}) }, .text = "a" };
    const page = box("port", &.{ line("lines", &.{words}), long });
    try expectDrawn(&page, ".red { display: inline; height: auto } .lines { display: block; height: 120px }", 50, 0, null);
}

/// A page that scrolls nothing around the scroll container of `children`.
fn paged(comptime children: []const Element) Element {
    return box("page", &.{box("port", children)});
}

const out = ".page { display: block; width: 200px; height: 400px } .out { display: block; height: 400px } ";

test "a sticky element in a box out of flow stays where a scroll container that does not hold the box's containing block scrolls" {
    const page = paged(&.{ box("space", &.{}), box("out", &.{red_box}), long });
    inline for (.{ "absolute", "fixed" }) |position| {
        const placed = out ++ ".out { position: " ++ position ++ " } ";
        try expectDrawn(&page, placed, 90, 80, null);
        // It is the containing block, and scrolls the box.
        try expectDrawn(&page, placed ++ ".port { transform: translateX(0) }", 90, 0, null);
    }
    try expectDrawn(&page, out ++ ".out { position: absolute } .port { position: relative }", 90, 0, null);
}

test "a sticky element in an absolute element of a root that scrolls sticks to it" {
    const page = box("port", &.{ box("space", &.{}), box("out", &.{red_box}), long });
    try expectDrawn(&page, ".out { display: block; position: absolute; height: 400px }", 90, 0, null);
}

test "the margins of a sticky element stay in its containing block (css-position-3 §3.4)" {
    const page = box("port", &.{ box("space", &.{}), box("frame", &.{ box("first", &.{}), red_box }), long });
    const rest = ".frame { display: flow-root; height: 200px } .first { display: block } ";
    // The block goes from 80 to 280.
    try expectDrawn(&page, rest, 250, 0, null);
    try expectDrawn(&page, rest ++ ".red { margin-bottom: 40px }", 250, -30, null);
    try expectDrawn(&page, rest ++ ".red { margin-bottom: 40% }", 250, -30, null);
    try expectDrawn(&page, rest ++ ".red { margin-bottom: -10px }", 280, -10, null);
    // One with no room for its margins stays where it lies.
    try expectDrawn(&page, rest ++ ".red { margin-bottom: 300px }", 100, -20, null);
    const above = rest ++ ".first { height: 150px } .red { top: auto; bottom: 0; ";
    try expectDrawn(&page, above ++ "}", 20, 80, null);
    try expectDrawn(&page, above ++ "margin-top: 30px }", 60, 80, null);
    try expectDrawn(&page, above ++ "margin-top: 30px }", 0, 110, null);
}

/// Expects that all of the first box of `color` in `window` shows, at `rect`.
fn expectWhole(window: *const TestWindow, color: Color, rect: geometry.Rect) !void {
    const placed = try window.renderer.placed(testing.allocator);
    defer testing.allocator.free(placed);
    for (placed) |drawn| if (std.meta.eql(drawn.record.color, color)) return testing.expectEqual(rect, drawn.shown());
    return error.NotDrawn;
}

test "a fixed box in a sticky element stays where the window has it, and nothing that scrolls the element cuts it (css-position-3 §2.1)" {
    const inner = comptime box("red", &.{ box("middle", &.{box("blue", &.{})}), box("white", &.{}) });
    const page = paged(&.{ box("space", &.{}), inner, long });
    const rest = ".page { display: block } .middle { display: block } .blue { position: fixed; left: 90px; top: 30px; width: 50px; height: 90px } .white { position: absolute; left: 0; bottom: -10px; width: 10px; height: 10px; background-color: #fff } ";
    const blue: Color = .rgb(0x0000ff);
    for ([_][]const u8{
        "",
        ".red { overflow: hidden }",
        ".red { opacity: 0.5 }",
        ".middle { opacity: 0.5 }",
        ".middle { position: sticky; top: 5px }",
        ".middle { position: relative; left: 10px }",
        ".blue { z-index: -1 }",
        ".red { z-index: 1 } .blue { z-index: 2 }",
    }) |other| {
        errdefer std.debug.print("{s}\n", .{other});
        const sheet = try std.mem.concat(testing.allocator, u8, &.{ scroller, rest, other });
        defer testing.allocator.free(sheet);
        var window = try examples.open(&page, sheet);
        defer window.deinit();
        for ([_]f32{ 0, 100, 100, 250, 20 }, 0..) |scrolled, i| {
            errdefer std.debug.print("step {d}\n", .{i});
            _ = window.core.scrollTo(Core.root, 0, .{ .y = scrolled });
            // The third frame paints it all again.
            if (i == 2) window.core.invalidate(Core.root);
            try window.frame();
            try testing.expectEqual(@max(80 - scrolled, 0), try topOf(&window, .rgb(0xff0000)));
            try expectWhole(&window, blue, .{ .x = 90, .y = 30, .w = 50, .h = 90 });
            const tape = window.core.tapeOf(0);
            const point: geometry.Point = .{ .x = 135, .y = 110 };
            try testing.expectEqual(point, layout_position.reach(tape, examples.find(&window, .named("blue")), point, 1));
        }
    }
    // What contains it takes it along.
    for ([_][]const u8{ ".red { transform: translateX(0) }", ".middle { filter: brightness(1) }", ".middle { will-change: transform }" }) |other| {
        errdefer std.debug.print("{s}\n", .{other});
        const css = try std.mem.concat(testing.allocator, u8, &.{ rest, other });
        defer testing.allocator.free(css);
        try expectDrawn(&page, css, 100, 0, 30);
    }
}
