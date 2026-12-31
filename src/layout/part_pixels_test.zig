//! Tests of the device pixels that boxes go to which stand between two of them:
//! inside an inline block or a float that a line puts there, in a box out of flow
//! and where insets move them.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const examples = @import("../css/cascade/examples.zig");
const Element = examples.Element;

fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

fn paragraph(comptime name: []const u8, comptime children: []const Element) Element {
    var element = box(name, children);
    element.is_paragraph = true;
    return element;
}

/// The page of a test stands at 4.4 along both axes, and a box of the class
/// `out` or `next` is 10.4 pixels high and wide.
const sheet = "* { display: block } .page { margin: 4.4px; width: 60px } .part { display: inline-block; vertical-align: top; flex-direction: row } .out, .next { width: 10.4px; height: 10.4px } ";

/// Expects the box `out` of `page` at `rect`, in this layout and in one after
/// another.
fn expectOut(page: *const Element, rest: []const u8, rect: geometry.Rect) !void {
    var buffer: [1024]u8 = undefined;
    const all = try std.mem.print(&buffer, "{s}{s}", .{ sheet, rest });
    errdefer std.debug.print("{s}\n", .{rest});
    var window = try examples.open(page, all);
    defer window.deinit();
    try testing.expectEqual(rect, examples.rect(&window, .named("out")));
    // What a layout notes is of that layout alone.
    for ([_]f32{ 120, 100 }) |width| {
        try window.resize(.{ .w = width, .h = 100 }, 1);
        try window.frame();
        try testing.expectEqual(rect, examples.rect(&window, .named("out")));
    }
}

const out = box("out", &.{});

test "a box in an inline block or a float goes to the pixels nearest where the line has it" {
    const alone = comptime paragraph("page", &.{box("part", &.{out})});
    // From 4.4 to 14.8.
    const whole: geometry.Rect = .{ .x = 4, .y = 4, .w = 11, .h = 11 };
    try expectOut(&alone, "", whole);
    try expectOut(&alone, ".part { display: block; float: left }", whole);
    try expectOut(&alone, ".part { display: inline-flex }", whole);
    try expectOut(&alone, ".part { display: inline-grid }", whole);
    // From 5.2 to 15.6.
    try expectOut(&alone, ".part { padding: .5px } .out { margin: .3px }", .{ .x = 5, .y = 5, .w = 11, .h = 11 });
    // From 14.8 to 25.2.
    const second = comptime paragraph("page", &.{box("part", &.{ box("next", &.{}), out })});
    try expectOut(&second, ".part { display: inline-flex }", .{ .x = 15, .y = 4, .w = 10, .h = 11 });
    try expectOut(&second, "", .{ .x = 4, .y = 15, .w = 11, .h = 10 });
    // An inline block in another, after one from 4.4 to 6.7.
    const nested = comptime paragraph("page", &.{paragraph("part", &.{ box("gap", &.{}), box("inner", &.{out}) })});
    try expectOut(&nested, ".gap, .inner { display: inline-block; vertical-align: top } .gap { width: 2.3px; height: 1px }", .{ .x = 7, .y = 4, .w = 10, .h = 11 });
}

test "a box at half a pixel goes to the pixel after it on either side of its line's start" {
    const page = comptime paragraph("page", &.{box("part", &.{out})});
    const rect: geometry.Rect = .{ .x = 4, .y = 4, .w = 10, .h = 10 };
    // From 3.5 to 13.9.
    for ([_][]const u8{ "", ".part { display: block; float: left }" }) |rest| {
        var buffer: [128]u8 = undefined;
        try expectOut(&page, try std.mem.print(&buffer, ".page {{ margin: 4px }} .part {{ margin: -.5px }} {s}", .{rest}), rect);
        try expectOut(&page, try std.mem.print(&buffer, ".page {{ margin: 3.5px }} {s}", .{rest}), rect);
    }
}

test "a box in an inline block goes to the same pixels in a column and beside columns" {
    const page = comptime paragraph("page", &.{ box("gap", &.{}), box("part", &.{ box("next", &.{}), out }) });
    const all = comptime box("all", &.{ page, box("beside", &.{box("text", &.{})}) });
    // From 6.7 to 17.1 across, and from 14.8 to 25.2 or to 26 down.
    const part = ".gap { display: inline-block; width: 2.3px; height: 1px } .text { height: 40px } ";
    const rect: geometry.Rect = .{ .x = 7, .y = 15, .w = 10, .h = 10 };
    try expectOut(&all, part, rect);
    try expectOut(&all, part ++ ".beside { column-count: 2 }", rect);
    try expectOut(&all, part ++ ".all { column-count: 1 }", rect);
    const lower: geometry.Rect = .{ .x = 7, .y = 16, .w = 10, .h = 10 };
    try expectOut(&all, part ++ ".part { padding-top: .8px }", lower);
    try expectOut(&all, part ++ ".part { padding-top: .8px } .beside { column-count: 2 }", lower);
    try expectOut(&all, part ++ ".part { padding-top: .8px } .all { column-count: 1 }", lower);
}

test "a vertical text at half a pixel goes to the same pixel beside columns" {
    const page = comptime page: {
        var words = paragraph("words", &.{});
        words.text = "ab";
        break :page box("page", &.{ box("part", &.{words}), box("beside", &.{}) });
    };
    inline for (.{ "vertical-rl", "vertical-lr", "sideways-lr" }) |mode| {
        const middle = sheet ++ ".page { margin: 4px } .part { display: flex; align-items: center; width: 25px; height: 60px; writing-mode: " ++ mode ++ " } .words { font: 12px/1 Inter } .beside { height: 40px } ";
        var alone = try examples.open(&page, middle);
        defer alone.deinit();
        var beside = try examples.open(&page, middle ++ ".beside { column-count: 2 }");
        defer beside.deinit();
        const expected = try alone.renderer.records(testing.allocator);
        defer testing.allocator.free(expected);
        const actual = try beside.renderer.records(testing.allocator);
        defer testing.allocator.free(actual);
        try testing.expect(expected.len >= 2);
        try testing.expectEqualSlices(@TypeOf(expected[0]), expected, actual);
    }
}

test "a box out of flow stands in the place that its container has between device pixels" {
    const page = comptime box("page", &.{out});
    const absolute = ".out { position: absolute } ";
    // The page is from 4.4 to 64.4 across and to 18.8 down.
    const tall = absolute ++ ".page { position: relative; height: 14.4px } ";
    try expectOut(&page, tall ++ ".out { left: 3.2px; top: .3px }", .{ .x = 8, .y = 5, .w = 10, .h = 10 });
    try expectOut(&page, tall ++ ".out { right: 0; bottom: 0 }", .{ .x = 54, .y = 8, .w = 10, .h = 11 });
    // At its static position, in a parent that is not positioned.
    try expectOut(&page, absolute ++ ".page { padding: .4px }", .{ .x = 5, .y = 5, .w = 10, .h = 10 });
    // In an inline box of an inline block, from 4.4 across.
    const line = comptime paragraph("page", &.{paragraph("part", &.{ box("line", &.{box("moved", &.{out})}), box("next", &.{}) })});
    try expectOut(&line, ".line { display: inline; position: relative } .next { display: inline-block } .part { font-size: 0; line-height: 0 } .moved { position: absolute; left: 3.3px; top: .2px }", .{ .x = 8, .y = 15, .w = 10, .h = 10 });
    // In an inline block, from 4.4 to 34.8.
    const inside = comptime paragraph("page", &.{box("part", &.{out})});
    const part = absolute ++ ".part { position: relative; width: 30.4px; height: 12px } ";
    try expectOut(&inside, part ++ ".out { left: 3.2px; top: .3px }", .{ .x = 8, .y = 5, .w = 10, .h = 10 });
    try expectOut(&inside, part ++ ".out { right: 3px; top: .3px }", .{ .x = 21, .y = 5, .w = 11, .h = 10 });
    try expectOut(&inside, absolute ++ ".part { padding: .4px }", .{ .x = 5, .y = 5, .w = 10, .h = 10 });
}

test "insets that move a box by a part of a pixel move each of its edges to the pixel nearest it" {
    const page = comptime box("page", &.{box("moved", &.{out})});
    // From 4.7 to 15.1.
    const near: geometry.Rect = .{ .x = 5, .y = 5, .w = 10, .h = 10 };
    try expectOut(&page, ".moved { position: relative; left: .3px; top: .3px }", near);
    try expectOut(&page, ".out { position: relative; left: .3px; top: .3px }", near);
    try expectOut(&page, ".moved, .out { position: relative; left: .15px; top: .15px }", near);
    const inside = comptime paragraph("page", &.{box("part", &.{out})});
    try expectOut(&inside, ".out { position: relative; left: .3px; top: .3px }", near);
    try expectOut(&inside, ".part { position: relative; left: .3px; top: .3px }", near);
    // The inline block itself, and with a margin, from 5 to 15.4.
    const own = comptime paragraph("page", &.{out});
    try expectOut(&own, ".out { display: inline-block; vertical-align: top; position: relative; left: .3px; top: .3px }", near);
    try expectOut(&own, ".out { display: inline-block; vertical-align: top; position: relative; left: .3px; top: .3px; margin: .3px }", near);
    try expectOut(&own, ".page { margin: 0 } .out { display: inline-block; vertical-align: top; position: relative; left: .5px; margin-left: 2.5px }", .{ .x = 3, .y = 0, .w = 10, .h = 10 });
    try expectOut(&own, ".out { float: left; position: relative; left: .3px; top: .3px }", near);
    // In a box out of flow, which stands at the 4.4 of its margin.
    const away = comptime box("page", &.{paragraph("moved", &.{box("part", &.{out})})});
    const absolute = ".page { margin: 0 } .moved { position: absolute; left: 4.4px; top: 4.4px; width: 60px } ";
    try expectOut(&away, absolute ++ ".part { position: relative; left: .3px; top: .3px }", near);
    try expectOut(&away, absolute ++ ".out { position: relative; left: .3px; top: .3px }", near);
    try expectOut(&away, absolute ++ ".part { float: left; position: relative; left: .3px; top: .3px }", near);
    // What stands in it takes its place from there, from 5 to 15.4.
    try expectOut(&page, ".moved { position: relative; left: .3px; top: .3px; height: 20px } .out { position: absolute; left: .3px; top: .3px }", .{ .x = 5, .y = 5, .w = 10, .h = 10 });
}

test "what a cell holds stands from where its column starts, though the line between them goes to a pixel" {
    const page = comptime box("page", &.{box("row", &.{ box("cell", &.{}), box("cell", &.{box("next", &.{})}), box("cell", &.{out}) })});
    const table = ".page { display: table; table-layout: fixed; border-collapse: collapse; margin: 4px } .row { display: table-row } .cell { display: table-cell; border: 1px solid } .out { margin: 0 auto } ";
    // The third column is from 71.17 to 104.5, and its content in the middle from
    // 82.63 to 93.03.
    try expectOut(&page, table ++ ".page { width: 101px }", .{ .x = 83, .y = 5, .w = 10, .h = 10 });
    // From 71.83 to 105.5, and from 83.47 to 93.87.
    try expectOut(&page, table ++ ".page { width: 102px }", .{ .x = 83, .y = 5, .w = 11, .h = 10 });
    // At the end of the cell, to 105 less the padding.
    try expectOut(&page, table ++ ".page { width: 102px } .out { margin: 0 0 0 auto } .cell { padding-right: .3px }", .{ .x = 94, .y = 5, .w = 11, .h = 10 });
}
