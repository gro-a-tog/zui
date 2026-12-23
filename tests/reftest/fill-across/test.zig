//! A row that fills its column wraps at the column's width, and a list
//! scrolled across to the end shows the end of what stands out of a row
//! that fills it.

const zui = @import("zui");

const bar: zui.geometry.Color = .rgb(0x7c2d12);

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .width = .{ .fixed = 400 }, .padding = .all(10), .gap = 12 });
    defer ui.close(page);
    declareWrapping(ui);

    const list = ui.scroll(.{
        .id = .named("list"),
        .width = .{ .fixed = 220 },
        .height = .{ .fixed = 130 },
        .padding = .all(10),
        .gap = 6,
        .scroll = .horizontal,
        .background = .rgb(0xfef3c7),
    });
    defer ui.close(list);
    // As `overflow: hidden` on the HTML side, it draws no scrollbar.
    ui.styleScrollbar(.{ .width = .none });
    ui.scrollTo(list, .{ .x = 1000 });
    for ([_]f32{ 120, 340, 150 }, 0..) |width, i| {
        const item = ui.open(.{ .id = .index(i), .width = .fill, .height = .{ .fixed = 30 }, .background = .rgb(0xfdba74) });
        defer ui.close(item);
        const held = ui.open(.{ .width = .{ .fixed = width }, .height = .{ .fixed = 14 }, .background = bar, .clip = i == 2 });
        defer ui.close(held);
        if (i == 2) ui.close(ui.open(.{ .width = .{ .fixed = 900 }, .height = .{ .fixed = 14 }, .background = .rgb(0x15803d) }));
    }
}

fn declareWrapping(ui: *zui.Ui) void {
    const column = ui.open(.{ .width = .{ .fixed = 300 } });
    defer ui.close(column);
    const row = ui.open(.{ .direction = .row, .wrap = .wrap, .width = .fill, .gap = 8, .line_gap = 8, .padding = .all(6), .background = .rgb(0xe2e8f0) });
    defer ui.close(row);
    for (0..3) |_| ui.close(ui.open(.{ .width = .{ .fixed = 130 }, .height = .{ .fixed = 20 }, .background = .rgb(0x1d4ed8) }));
}
