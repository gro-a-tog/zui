//! Borders: even, a different width on each side, around a child, and one
//! pixel wide. A border in zui takes no layout space, so where the page has
//! a CSS border, the padding here is the page's padding plus the border.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
    defer ui.close(row);
    {
        const even = ui.open(.{ .width = .{ .fixed = 80 }, .height = .{ .fixed = 60 }, .background = .rgb(0xfef9c3), .border = .{ .widths = .all(2), .color = .rgb(0xca8a04) } });
        ui.close(even);
    }
    {
        const sides = ui.open(.{
            .width = .{ .fixed = 80 },
            .height = .{ .fixed = 60 },
            .background = .rgb(0xe0f2fe),
            .border = .{ .widths = .{ .top = 1, .right = 3, .bottom = 6, .left = 9 }, .color = .rgb(0x0369a1) },
        });
        ui.close(sides);
    }
    {
        const frame = ui.open(.{ .padding = .all(4 + 4), .background = .rgb(0xf3e8ff), .border = .{ .widths = .all(4), .color = .rgb(0x7e22ce) } });
        defer ui.close(frame);
        const inner = ui.open(.{ .width = .{ .fixed = 40 }, .height = .{ .fixed = 40 }, .background = .rgb(0xa855f7) });
        ui.close(inner);
    }
    {
        const hairline = ui.open(.{ .width = .{ .fixed = 60 }, .height = .{ .fixed = 60 }, .background = .rgb(0xffffff), .border = .{ .widths = .all(1), .color = .rgb(0x000000) } });
        ui.close(hairline);
    }
}
