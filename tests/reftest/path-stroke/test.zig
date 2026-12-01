//! Paths that a view's code builds, stroked: a corner in a miter, a round
//! and a bevel join, a sharper corner whose miter passes the limit and is
//! beveled, then a line in each cap, a closed square filled and stroked over
//! its fill, whose start gets a join, and a cubic curve, as SVG draws them
//! in the page.

const std = @import("std");
const zui = @import("zui");

const square: zui.style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 } };

pub fn declare(ui: *zui.Ui) void {
    var memory: [16 * 1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    draw(ui, fixed.allocator()) catch @panic("the paths outgrew their memory");
}

fn draw(ui: *zui.Ui, gpa: std.mem.Allocator) !void {
    const black: zui.geometry.Color = .rgb(0x000000);
    var b: zui.path.Builder = .empty;
    {
        const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .all(8) });
        defer ui.close(row);
        try b.moveTo(gpa, .{ .x = 12, .y = 68 });
        try b.lineTo(gpa, .{ .x = 40, .y = 16 });
        try b.lineTo(gpa, .{ .x = 68, .y = 68 });
        for ([_]zui.path.Join{ .miter, .round, .bevel }) |join| {
            ui.path(b.path(), square, .{ .stroke = .{ .color = black, .width = 10, .join = join } });
        }
        b.clearRetainingCapacity();
        try b.moveTo(gpa, .{ .x = 30, .y = 74 });
        try b.lineTo(gpa, .{ .x = 40, .y = 14 });
        try b.lineTo(gpa, .{ .x = 50, .y = 74 });
        ui.path(b.path(), square, .{ .stroke = .{ .color = black, .width = 6 } });
    }
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .symmetric(8, 0) });
    defer ui.close(row);
    const blue: zui.geometry.Color = .rgb(0x1f77b4);
    {
        // Two lines in one box, as two paths in one svg.
        const both = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 } });
        defer ui.close(both);
        b.clearRetainingCapacity();
        try b.moveTo(gpa, .{ .x = 16, .y = 20 });
        try b.lineTo(gpa, .{ .x = 64, .y = 20 });
        ui.path(b.path(), .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 40 } }, .{ .stroke = .{ .color = blue, .width = 12, .cap = .butt } });
        ui.path(b.path(), .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 40 } }, .{ .stroke = .{ .color = blue, .width = 12, .cap = .round } });
    }
    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 16, .y = 40 });
    try b.lineTo(gpa, .{ .x = 64, .y = 40 });
    ui.path(b.path(), square, .{ .stroke = .{ .color = blue, .width = 12, .cap = .square } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 16, .y = 16 });
    try b.lineTo(gpa, .{ .x = 64, .y = 16 });
    try b.lineTo(gpa, .{ .x = 64, .y = 64 });
    try b.lineTo(gpa, .{ .x = 16, .y = 64 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .fill = .rgb(0xff7f0e), .stroke = .{ .color = .rgb(0x2ca02c), .width = 8 } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 8, .y = 70 });
    try b.cubicTo(gpa, .{ .x = 8, .y = 8 }, .{ .x = 72, .y = 72 }, .{ .x = 72, .y = 10 });
    ui.path(b.path(), square, .{ .stroke = .{ .color = .rgb(0xd62728), .width = 6, .cap = .round } });
}
