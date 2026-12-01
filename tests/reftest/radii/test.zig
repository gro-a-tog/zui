//! Rounded corners: even, a different radius on each corner, a pill, a
//! circle, and two with a border that follows the curve.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
        defer ui.close(row);
        const shapes = [_]struct { w: f32, h: f32, color: u24, radius: zui.geometry.Corners }{
            .{ .w = 80, .h = 60, .color = 0xfb7185, .radius = .all(10) },
            .{ .w = 80, .h = 60, .color = 0x34d399, .radius = .{ .top_left = 0, .top_right = 8, .bottom_right = 16, .bottom_left = 24 } },
            .{ .w = 90, .h = 36, .color = 0x60a5fa, .radius = .all(18) },
            .{ .w = 60, .h = 60, .color = 0xfcd34d, .radius = .all(30) },
        };
        for (shapes, 0..) |shape, index| {
            const node = ui.open(.{ .id = .index(index), .width = .{ .fixed = shape.w }, .height = .{ .fixed = shape.h }, .background = .rgb(shape.color), .radius = shape.radius });
            ui.close(node);
        }
    }
    {
        const row = ui.open(.{ .direction = .row, .padding = .symmetric(10, 0), .gap = 12 });
        defer ui.close(row);
        const thin = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .background = .rgb(0xecfeff), .border = .{ .widths = .all(3), .color = .rgb(0x0e7490) }, .radius = .all(12) });
        ui.close(thin);
        const thick = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .background = .rgb(0xfff7ed), .border = .{ .widths = .all(6), .color = .rgb(0xc2410c) }, .radius = .all(20) });
        ui.close(thick);
    }
}
