//! Closed contours stroked in dashes whose last dash runs through the
//! contour's start: a square with mitred corners, a triangle with round
//! joins, a circle of two arcs, and a square whose one dash is longer than
//! it. SVG 2 §stroke-dashing joins the last dash of a closed subpath to
//! its first, so each corner at the start has a join and no caps.

const std = @import("std");
const zui = @import("zui");

const square: zui.style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 } };

pub fn declare(ui: *zui.Ui) void {
    var memory: [8 * 1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    draw(ui, fixed.allocator()) catch @panic("the paths outgrew their memory");
}

fn draw(ui: *zui.Ui, gpa: std.mem.Allocator) !void {
    const row = ui.open(.{ .direction = .row, .gap = 12, .padding = .all(12) });
    defer ui.close(row);
    var b: zui.path.Builder = .empty;
    try b.moveTo(gpa, .{ .x = 12, .y = 12 });
    try b.lineTo(gpa, .{ .x = 68, .y = 12 });
    try b.lineTo(gpa, .{ .x = 68, .y = 68 });
    try b.lineTo(gpa, .{ .x = 12, .y = 68 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0x2ca02c), .width = 6, .dashes = &.{ 20, 6 } } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 40, .y = 10 });
    try b.lineTo(gpa, .{ .x = 70, .y = 66 });
    try b.lineTo(gpa, .{ .x = 10, .y = 66 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0xd62728), .width = 6, .dashes = &.{ 26, 8 }, .join = .round } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 68, .y = 40 });
    try b.arcTo(gpa, .{ .w = 28, .h = 28 }, 0, false, true, .{ .x = 12, .y = 40 });
    try b.arcTo(gpa, .{ .w = 28, .h = 28 }, 0, false, true, .{ .x = 68, .y = 40 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0x9467bd), .width = 5, .dashes = &.{ 18, 6 } } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 10, .y = 10 });
    try b.lineTo(gpa, .{ .x = 70, .y = 10 });
    try b.lineTo(gpa, .{ .x = 70, .y = 70 });
    try b.lineTo(gpa, .{ .x = 10, .y = 70 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0x1f77b4), .width = 4, .dashes = &.{300} } });
}
