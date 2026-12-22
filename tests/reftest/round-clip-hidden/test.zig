//! Boxes with rounded corners that clip, as `overflow: hidden` does, with a
//! border and without, as css-backgrounds-3 §corner-clipping cuts them.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(20), .gap = 20 });
    defer ui.close(row);
    {
        const box = ui.open(.{
            .width = .{ .fixed = 160 },
            .height = .{ .fixed = 120 },
            .clip = true,
            .radius = .all(30),
            .background = .rgb(0xe5e7eb),
            .border = .{ .widths = .all(6), .color = .rgb(0x1e3a8a) },
        });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .{ .fixed = 148 }, .height = .{ .fixed = 108 }, .background = .rgb(0xf59e0b) }));
    }
    {
        const box = ui.open(.{ .width = .{ .fixed = 160 }, .height = .{ .fixed = 120 }, .clip = true, .radius = .all(60), .background = .rgb(0xe5e7eb) });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 160 }, .background = .rgb(0x2563eb) }));
    }
}
