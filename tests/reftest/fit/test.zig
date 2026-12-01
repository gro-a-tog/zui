//! Elements that fit their content: a row with a different padding on each
//! side, holding a box with padding around one child and a column with
//! padding and a gap around two.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{
        .direction = .row,
        .padding = .{ .top = 16, .right = 12, .bottom = 8, .left = 4 },
        .gap = 10,
        .background = .rgb(0xfde68a),
    });
    defer ui.close(row);
    {
        const frame = ui.open(.{ .padding = .all(5), .background = .rgb(0xf59e0b) });
        defer ui.close(frame);
        const inner = ui.open(.{ .width = .{ .fixed = 30 }, .height = .{ .fixed = 50 }, .background = .rgb(0x78350f) });
        ui.close(inner);
    }
    {
        const stack = ui.open(.{ .padding = .symmetric(20, 10), .gap = 3, .background = .rgb(0xd97706) });
        defer ui.close(stack);
        for ([_]f32{ 40, 60 }, 0..) |width, index| {
            const bar = ui.open(.{ .id = .index(index), .width = .{ .fixed = width }, .height = .{ .fixed = 10 }, .background = .rgb(0x451a03) });
            ui.close(bar);
        }
    }
}
