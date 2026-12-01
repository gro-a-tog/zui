//! Paths that a view's code builds, filled: a star whose one contour
//! crosses itself and two squares one inside the other, each by the nonzero
//! and the even-odd rule, then a heart of cubic curves, a parabola of a
//! quadratic one, a circle of two arcs, and a large arc beside an arc of a
//! turned ellipse, as SVG's path data draws them in the page.

const std = @import("std");
const zui = @import("zui");

const square: zui.style.Box = .{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 80 } };

pub fn declare(ui: *zui.Ui) void {
    var memory: [16 * 1024]u8 = undefined;
    var fixed: std.heap.FixedBufferAllocator = .init(&memory);
    draw(ui, fixed.allocator()) catch @panic("the paths outgrew their memory");
}

fn draw(ui: *zui.Ui, gpa: std.mem.Allocator) !void {
    var b: zui.path.Builder = .empty;
    {
        const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .all(8) });
        defer ui.close(row);
        try b.moveTo(gpa, .{ .x = 40, .y = 4 });
        try b.lineTo(gpa, .{ .x = 61.16, .y = 69.12 });
        try b.lineTo(gpa, .{ .x = 5.76, .y = 28.88 });
        try b.lineTo(gpa, .{ .x = 74.24, .y = 28.88 });
        try b.lineTo(gpa, .{ .x = 18.84, .y = 69.12 });
        try b.close(gpa);
        ui.path(b.path(), square, .{ .fill = .rgb(0x1f77b4) });
        ui.path(b.path(), square, .{ .fill = .rgb(0x1f77b4), .fill_rule = .even_odd });

        b.clearRetainingCapacity();
        for ([_][2]f32{ .{ 8, 72 }, .{ 24, 56 } }) |sides| {
            try b.moveTo(gpa, .{ .x = sides[0], .y = sides[0] });
            try b.lineTo(gpa, .{ .x = sides[1], .y = sides[0] });
            try b.lineTo(gpa, .{ .x = sides[1], .y = sides[1] });
            try b.lineTo(gpa, .{ .x = sides[0], .y = sides[1] });
            try b.close(gpa);
        }
        ui.path(b.path(), square, .{ .fill = .rgb(0x2ca02c) });
        ui.path(b.path(), square, .{ .fill = .rgb(0x2ca02c), .fill_rule = .even_odd });
    }
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .symmetric(8, 0) });
    defer ui.close(row);
    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 40, .y = 70 });
    try b.cubicTo(gpa, .{ .x = 10, .y = 50 }, .{ .x = 4, .y = 26 }, .{ .x = 20, .y = 16 });
    try b.cubicTo(gpa, .{ .x = 30, .y = 10 }, .{ .x = 40, .y = 18 }, .{ .x = 40, .y = 26 });
    try b.cubicTo(gpa, .{ .x = 40, .y = 18 }, .{ .x = 50, .y = 10 }, .{ .x = 60, .y = 16 });
    try b.cubicTo(gpa, .{ .x = 76, .y = 26 }, .{ .x = 70, .y = 50 }, .{ .x = 40, .y = 70 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .fill = .rgb(0xd62728) });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 8, .y = 72 });
    try b.quadTo(gpa, .{ .x = 40, .y = -8 }, .{ .x = 72, .y = 72 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .fill = .rgb(0x9467bd) });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 8, .y = 40 });
    try b.arcTo(gpa, .{ .w = 32, .h = 32 }, 0, false, true, .{ .x = 72, .y = 40 });
    try b.arcTo(gpa, .{ .w = 32, .h = 32 }, 0, false, true, .{ .x = 8, .y = 40 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .fill = .rgb(0xff7f0e) });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = 16, .y = 48 });
    try b.arcTo(gpa, .{ .w = 24, .h = 24 }, 0, true, false, .{ .x = 48, .y = 16 });
    try b.close(gpa);
    try b.moveTo(gpa, .{ .x = 12, .y = 76 });
    try b.arcTo(gpa, .{ .w = 34, .h = 16 }, -30, false, true, .{ .x = 76, .y = 50 });
    try b.close(gpa);
    ui.path(b.path(), square, .{ .fill = .rgb(0x8c564b) });
}
