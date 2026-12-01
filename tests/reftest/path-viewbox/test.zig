//! A path drawn at any size: a check of a grid of 24 at 24, 48 and 96
//! pixels, its stroke scaled with it, a ring in a box wider than its view
//! box, centered, a triangle in a view box that starts above and left of
//! the origin, a lens in a box taller than its view box, and a cross that
//! reaches past its box, which cuts it, as SVG's `viewBox` draws them with
//! its default `preserveAspectRatio`.

const std = @import("std");
const zui = @import("zui");

const gray: zui.geometry.Color = .rgb(0xdddddd);

fn box(w: f32, h: f32, background: ?zui.geometry.Color) zui.style.Box {
    return .{ .width = .{ .fixed = w }, .height = .{ .fixed = h }, .background = background orelse .transparent };
}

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
        try b.moveTo(gpa, .{ .x = 4, .y = 12 });
        try b.lineTo(gpa, .{ .x = 10, .y = 18 });
        try b.lineTo(gpa, .{ .x = 20, .y = 6 });
        const check: zui.path.Look = .{
            .stroke = .{ .color = .rgb(0x000000), .width = 2, .cap = .round, .join = .round },
            .view_box = .{ .w = 24, .h = 24 },
        };
        for ([_]f32{ 24, 48, 96 }) |side| ui.path(b.path(), box(side, side, null), check);

        b.clearRetainingCapacity();
        try b.moveTo(gpa, .{ .x = 12, .y = 2 });
        try b.arcTo(gpa, .{ .w = 10, .h = 10 }, 0, true, true, .{ .x = 11.99, .y = 2 });
        try b.close(gpa);
        try b.moveTo(gpa, .{ .x = 12, .y = 6 });
        try b.arcTo(gpa, .{ .w = 6, .h = 6 }, 0, true, false, .{ .x = 12.01, .y = 6 });
        try b.close(gpa);
        ui.path(b.path(), box(160, 96, gray), .{ .fill = .rgb(0x1f77b4), .view_box = .{ .w = 24, .h = 24 } });
    }
    const row = ui.open(.{ .direction = .row, .gap = 8, .padding = .symmetric(8, 0) });
    defer ui.close(row);
    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{});
    try b.lineTo(gpa, .{ .x = 20 });
    try b.lineTo(gpa, .{ .x = 10, .y = 10 });
    try b.close(gpa);
    ui.path(b.path(), box(120, 60, gray), .{
        .fill = .rgb(0xd62728),
        .stroke = .{ .color = .rgb(0x000000), .width = 1 },
        .view_box = .{ .x = -10, .y = -10, .w = 40, .h = 20 },
    });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .y = 15 });
    try b.quadTo(gpa, .{ .x = 15 }, .{ .x = 30, .y = 15 });
    try b.quadTo(gpa, .{ .x = 15, .y = 30 }, .{ .y = 15 });
    try b.close(gpa);
    ui.path(b.path(), box(60, 120, gray), .{ .fill = .rgb(0x2ca02c), .view_box = .{ .w = 30, .h = 30 } });

    b.clearRetainingCapacity();
    try b.moveTo(gpa, .{ .x = -10, .y = 25 });
    try b.lineTo(gpa, .{ .x = 60, .y = 25 });
    try b.moveTo(gpa, .{ .x = 25, .y = -10 });
    try b.lineTo(gpa, .{ .x = 25, .y = 60 });
    ui.path(b.path(), box(100, 100, gray), .{ .stroke = .{ .color = .rgb(0x9467bd), .width = 6 }, .view_box = .{ .w = 50, .h = 50 } });
}
