//! A scroll container with rounded corners and a border, scrolled 70
//! down through eight rows 40 high. The curve of its padding edge stays
//! where the container is and cuts the rows that scroll under it.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const list = ui.open(.{
        .id = .named("list"),
        .display = .block,
        .width = .{ .fixed = 300 },
        .height = .{ .fixed = 200 },
        .margin = .all(20),
        .scroll = .vertical,
        .radius = .all(48),
        .background = .rgb(0xe5e7eb),
        .border = .{ .widths = .all(4), .color = .rgb(0x334155) },
    });
    defer ui.close(list);
    // As `overflow: hidden` on the HTML side, it draws no scrollbar.
    ui.styleScrollbar(.{ .width = .none });
    {
        const rows = ui.open(.{ .display = .block, .width = .fill });
        defer ui.close(rows);
        for (0..8) |i| ui.close(ui.open(.{ .id = .index(i), .display = .block, .width = .fill, .height = .{ .fixed = 40 }, .background = .rgb(if (i % 2 == 0) 0x93c5fd else 0x86efac) }));
    }
    ui.scrollTo(list, .{ .y = 70 });
}
