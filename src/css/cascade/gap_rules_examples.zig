//! The lines in the gaps of grids, flex containers and columns (css-gaps-1),
//! as tests that cascade a sheet read at run time over a window's tree.

const std = @import("std");
const testing = std.testing;
const geometry = @import("../../geometry.zig");
const style = @import("../../style.zig");
const Core = @import("../../Window.zig");
const examples = @import("examples.zig");
const Rect = geometry.Rect;
const Element = examples.Element;
const classes = examples.classes;
const open = examples.open;

/// A box of class `name`, named after it, around `children`.
fn box(comptime name: []const u8, comptime children: []const Element) Element {
    return .{ .box = .{ .id = .named(name), .classes = classes(&.{name}) }, .children = children };
}

/// Expects the rectangles of what is drawn in `color` to be `expected`, in
/// order.
fn expectDrawn(window: anytype, color: geometry.Color, expected: []const Rect) !void {
    const records = try window.renderer.records(testing.allocator);
    defer testing.allocator.free(records);
    var drawn: std.ArrayList(Rect) = .empty;
    defer drawn.deinit(testing.allocator);
    for (records) |record| if (std.meta.eql(record.color, color)) try drawn.append(testing.allocator, record.rect);
    try testing.expectEqualSlices(Rect, expected, drawn.items);
}

test "lines cross in the gaps of a grid, css-gaps-1 §3" {
    const four = [_]Element{ .{}, .{}, .{}, .{} };
    var window = try open(&box("page", &.{ box("text", &.{}), box("grid", &four) }),
        \\.page { display: block }
        \\.grid { display: grid; width: 100px; height: 60px; grid-template-columns: 1fr 1fr; gap: 10px; column-rule: 4px solid red; row-rule: 2px solid blue }
    );
    defer window.deinit();
    try expectDrawn(&window, .rgb(0xff0000), &.{ .{ .x = 48, .y = 0, .w = 4, .h = 60 } });
    try expectDrawn(&window, .rgb(0x0000ff), &.{ .{ .x = 0, .y = 29, .w = 100, .h = 2 } });
}

test "a line ends where two items of a flex line lie over each other, css-gaps-1 §3.1.2" {
    const items = [_]Element{ box("one", &.{}), box("two", &.{}), box("three", &.{}), box("four", &.{}) };
    var window = try open(&.{ .box = .{ .id = .named("flex"), .classes = classes(&.{"flex"}), .direction = .row, .gap = -4 }, .children = &items },
        \\.flex { flex-wrap: wrap; width: 100px; height: 60px; row-gap: 10px; row-rule: 2px solid blue; row-rule-break: intersection }
        \\.one, .two, .three, .four { width: 40px; height: 25px; flex-shrink: 0 }
    );
    defer window.deinit();
    try expectDrawn(&window, .rgb(0x0000ff), &.{ .{ .x = 0, .y = 29, .w = 40, .h = 2 }, .{ .x = 36, .y = 29, .w = 64, .h = 2 } });
}
