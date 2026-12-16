//! Rounded clips inside rounded clips, each of which keeps both curves: a
//! box whose child, rounded and clipping too, starts inside it and runs
//! past its bottom-right corner, and a box rounded at two opposite corners
//! around one rounded at the other two.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(20), .gap = 20 });
    defer ui.close(row);
    {
        const outer = ui.open(.{
            .width = .{ .fixed = 200 },
            .height = .{ .fixed = 160 },
            .clip = true,
            .radius = .all(40),
            .background = .rgb(0xe5e7eb),
            .border = .{ .widths = .all(4), .color = .rgb(0x334155) },
        });
        defer ui.close(outer);
        const inner = ui.open(.{
            .width = .{ .fixed = 180 },
            .height = .{ .fixed = 150 },
            .margin = .{ .top = .{ .fixed = 40 }, .left = .{ .fixed = 60 } },
            .clip = true,
            .radius = .all(30),
        });
        defer ui.close(inner);
        ui.close(ui.open(.{ .width = .{ .fixed = 200 }, .height = .{ .fixed = 200 }, .background = .rgb(0x16a34a) }));
    }
    {
        const outer = ui.open(.{
            .width = .{ .fixed = 130 },
            .height = .{ .fixed = 160 },
            .clip = true,
            .radius = .{ .top_left = 65, .bottom_right = 65 },
            .background = .rgb(0xe5e7eb),
        });
        defer ui.close(outer);
        const inner = ui.open(.{
            .width = .{ .fixed = 110 },
            .height = .{ .fixed = 140 },
            .margin = .all(10),
            .clip = true,
            .radius = .{ .top_right = 55, .bottom_left = 55 },
        });
        defer ui.close(inner);
        ui.close(ui.open(.{ .width = .{ .fixed = 110 }, .height = .{ .fixed = 140 }, .background = .rgb(0xdb2777) }));
    }
}
