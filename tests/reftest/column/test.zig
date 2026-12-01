//! A column of fixed boxes with a gap, on a background that fits them and
//! its padding.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .gap = 6, .padding = .symmetric(8, 12), .background = .rgb(0xe5e7eb) });
    defer ui.close(column);
    const boxes = [_]struct { w: f32, h: f32, color: u24 }{
        .{ .w = 120, .h = 24, .color = 0xef4444 },
        .{ .w = 80, .h = 36, .color = 0x22c55e },
        .{ .w = 160, .h = 12, .color = 0x3b82f6 },
    };
    for (boxes, 0..) |box, index| {
        const node = ui.open(.{ .id = .index(index), .width = .{ .fixed = box.w }, .height = .{ .fixed = box.h }, .background = .rgb(box.color) });
        ui.close(node);
    }
}
