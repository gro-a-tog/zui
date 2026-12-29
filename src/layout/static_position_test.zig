//! Tests of where a box out of flow stands that no inset places (CSS 2.2
//! §10.3.7, §10.6.4), and in what an inline box of blocks alone (§10.1).

const std = @import("std");
const testing = std.testing;
const geometry = @import("../geometry.zig");
const examples = @import("../css/cascade/examples.zig");
const Element = examples.Element;

fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = examples.classes(&.{name}) }, .children = children };
}

/// Expects the box `out` of `page` at `x` and `y`.
fn expectAt(page: *const Element, sheet: []const u8, x: f32, y: f32) !void {
    var window = try examples.open(page, sheet);
    defer window.deinit();
    const rect = examples.rect(&window, .named("out"));
    errdefer std.debug.print("{s}\n", .{sheet});
    try testing.expectEqual(geometry.Point{ .x = x, .y = y }, geometry.Point{ .x = rect.x, .y = rect.y });
}

const out = box("out", &.{box("in", &.{})});
const plain = "* { display: block } .out { position: absolute; width: 10px; height: 10px } ";

test "a box out of flow stands beside a float of a block before it, unless that block keeps its floats" {
    const page = comptime box("page", &.{ box("before", &.{box("float", &.{})}), out });
    const sheet = plain ++ ".page { width: 100px } .before { height: 20px } .float { float: left; width: 40px; height: 80px } .out { display: inline } ";
    try expectAt(&page, sheet, 40, 20);
    try expectAt(&page, sheet ++ ".float { float: right } .page { direction: rtl }", 50, 20);
    try expectAt(&page, sheet ++ ".before { overflow: hidden }", 0, 20);
    try expectAt(&page, sheet ++ ".float { height: 20px }", 0, 20);
}

test "a box out of flow alone in a cell stands where the cell's vertical-align puts content of no height" {
    const page = comptime box("table", &.{box("row", &.{box("cell", &.{out})})});
    const sheet = plain ++ ".table { display: table } .row { display: table-row } .cell { display: table-cell; width: 60px; height: 100px } ";
    try expectAt(&page, sheet ++ ".cell { vertical-align: top }", 0, 0);
    try expectAt(&page, sheet ++ ".cell { vertical-align: middle }", 0, 50);
    try expectAt(&page, sheet ++ ".cell { vertical-align: bottom }", 0, 100);
}

test "an inline box that holds a block alone is a containing block of no width, at the start of its lines" {
    const page: Element = comptime .{
        .box = .{ .id = .named("page"), .classes = examples.classes(&.{"page"}) },
        .children = &.{box("around", &.{box("block", &.{out})})},
        .is_paragraph = true,
    };
    const sheet = plain ++ ".page { width: 100px } .around { display: inline; position: relative } .block { height: 20px } .out { width: 80%; left: 0; top: 0 } ";
    inline for (.{ "", ".page { direction: rtl }" }, .{ 0, 100 }) |rest, x| {
        var window = try examples.open(&page, sheet ++ rest);
        defer window.deinit();
        const rect = examples.rect(&window, .named("out"));
        try testing.expectEqual(.{ x, 0 }, .{ rect.x, rect.w });
    }
}
