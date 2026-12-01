//! Paths that a view's code builds, stroked in dashes: a line in a pattern
//! of two lengths, with an offset, in one of four, and in one of odd length
//! with round caps, then a closed square that starts in the middle of a
//! side, a corner whose dash turns it, a circle of two arcs and a parabola,
//! as SVG's `stroke-dasharray` and `stroke-dashoffset` draw them in the page.

const std = @import("std");
const zui = @import("zui");

const square: zui.style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 } };
const strip: zui.style.Box = .{ .width = .{ .fixed = 360 }, .height = .{ .fixed = 16 } };

pub fn declare(ui: *zui.Ui) void {
    var memory: [16 * 1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    draw(ui, fixed.allocator()) catch @panic("the paths outgrew their memory");
}

fn draw(ui: *zui.Ui, gpa: std.mem.Allocator) !void {
    const black: zui.geometry.Color = .rgb(0x000000);
    const blue: zui.geometry.Color = .rgb(0x1f77b4);
    var b: zui.path.Builder = .empty;
    {
        const column = ui.open(.{ .gap = 8, .padding = .all(8) });
        defer ui.close(column);
        try b.moveTo(gpa, .{ .x = 8, .y = 8 });
        try b.lineTo(gpa, .{ .x = 352, .y = 8 });
        ui.path(b.path(), strip, .{ .stroke = .{ .color = black, .width = 4, .dashes = &.{ 12, 6 } } });
        ui.path(b.path(), strip, .{ .stroke = .{ .color = black, .width = 4, .dashes = &.{ 12, 6 }, .dash_offset = 9 } });
        ui.path(b.path(), strip, .{ .stroke = .{ .color = blue, .width = 6, .dashes = &.{ 4, 4, 16, 4 } } });
        ui.path(b.path(), strip, .{ .stroke = .{ .color = blue, .width = 6, .dashes = &.{10}, .cap = .round } });
    }
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .symmetric(8, 0) });
    defer ui.close(row);
    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 40, .y = 12 });
    try b.lineTo(gpa, .{ .x = 68, .y = 12 });
    try b.lineTo(gpa, .{ .x = 68, .y = 68 });
    try b.lineTo(gpa, .{ .x = 12, .y = 68 });
    try b.lineTo(gpa, .{ .x = 12, .y = 12 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0x2ca02c), .width = 4, .dashes = &.{ 8, 4 } } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 12, .y = 68 });
    try b.lineTo(gpa, .{ .x = 40, .y = 12 });
    try b.lineTo(gpa, .{ .x = 68, .y = 68 });
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0xd62728), .width = 6, .dashes = &.{ 20, 6 }, .join = .round } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 72, .y = 40 });
    try b.arcTo(gpa, .{ .w = 32, .h = 32 }, 0, false, true, .{ .x = 8, .y = 40 });
    try b.arcTo(gpa, .{ .w = 32, .h = 32 }, 0, false, true, .{ .x = 72, .y = 40 });
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0x9467bd), .width = 4, .dashes = &.{ 10, 5 } } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 8, .y = 72 });
    try b.quadTo(gpa, .{ .x = 40, .y = -8 }, .{ .x = 72, .y = 72 });
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0xff7f0e), .width = 3, .dashes = &.{ 6, 3 } } });
}
