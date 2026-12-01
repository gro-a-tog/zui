//! Children sized as fractions of their parent's content box, on both axes.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .width = .{ .fixed = 400 }, .height = .{ .fixed = 120 }, .padding = .all(20), .background = .rgb(0xdcfce7) });
    defer ui.close(row);
    const boxes = [_]struct { w: f32, h: f32, color: u24 }{
        .{ .w = 0.25, .h = 0.5, .color = 0x15803d },
        .{ .w = 0.5, .h = 1, .color = 0x4ade80 },
        .{ .w = 0.1, .h = 0.25, .color = 0x052e16 },
    };
    for (boxes, 0..) |box, index| {
        const node = ui.open(.{ .id = .index(index), .width = .{ .percent = box.w }, .height = .{ .percent = box.h }, .background = .rgb(box.color) });
        ui.close(node);
    }
}
