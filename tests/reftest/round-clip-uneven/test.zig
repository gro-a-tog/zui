//! Rounded clips whose padding edges curve unevenly: a box with a
//! different radius at each corner and a different border width on each
//! side, whose inner corners are ellipses, and a box whose radii overlap
//! along its short sides and shrink together, as css-backgrounds-3
//! §corner-overlap shrinks them, around children that run past them.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(20), .gap = 20 });
    defer ui.close(row);
    {
        const box = ui.open(.{
            .width = .{ .fixed = 220 },
            .height = .{ .fixed = 140 },
            .clip = true,
            .radius = .{ .top_left = 50, .top_right = 10, .bottom_right = 70, .bottom_left = 25 },
            .background = .rgb(0xe5e7eb),
            .border = .{ .widths = .{ .top = 4, .right = 14, .bottom = 8, .left = 20 }, .color = .rgb(0x7c2d12) },
        });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .{ .fixed = 260 }, .height = .{ .fixed = 180 }, .background = .rgb(0x0891b2) }));
    }
    {
        const box = ui.open(.{
            .width = .{ .fixed = 120 },
            .height = .{ .fixed = 80 },
            .clip = true,
            .radius = .all(60),
            .background = .rgb(0xe5e7eb),
            .border = .{ .widths = .all(10), .color = .rgb(0x4c1d95) },
        });
        defer ui.close(box);
        ui.close(ui.open(.{ .width = .{ .fixed = 120 }, .height = .{ .fixed = 80 }, .background = .rgb(0xf472b6) }));
    }
}
