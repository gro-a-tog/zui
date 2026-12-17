//! A modal dialog over a list scrolled 60 down. The sheet sizes and
//! borders the dialog by `dialog:modal`, which the top layer centres in the
//! window, and dims the window under it by `::backdrop`.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const list = ui.open(.{
        .id = .named("list"),
        .display = .block,
        .width = .{ .fixed = 300 },
        .height = .{ .fixed = 200 },
        .margin = .{ .top = .{ .fixed = 20 }, .right = .{ .fixed = 50 }, .bottom = .{ .fixed = 20 }, .left = .{ .fixed = 50 } },
        .scroll = .vertical,
        .background = .rgb(0xe5e7eb),
    });
    // As `overflow: hidden` on the HTML side, it draws no scrollbar.
    ui.styleScrollbar(.{ .width = .none });
    for (0..8) |i| ui.close(ui.open(.{ .id = .index(i), .display = .block, .width = .fill, .height = .{ .fixed = 40 }, .background = .rgb(if (i % 2 == 0) 0x93c5fd else 0x86efac) }));
    ui.scrollTo(list, .{ .y = 60 });
    ui.close(list);

    const dialog = ui.openModal(.{}, .{ .name = "Recovery key" });
    defer ui.close(dialog.node);
    const title = ui.openParagraph(.{}, .{});
    ui.write("Enter your recovery key", .{});
    ui.closeParagraph(title);
    ui.close(ui.open(.{ .width = .{ .fixed = 204 }, .height = .{ .fixed = 28 }, .border = .{ .widths = .all(1), .color = .rgb(0x94a3b8) }, .background = .rgb(0xf8fafc) }));
    const buttons = ui.open(.{ .direction = .row, .gap = 8 });
    defer ui.close(buttons);
    ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 28 }, .background = .rgb(0x1d4ed8) }));
    ui.close(ui.open(.{ .width = .{ .fixed = 70 }, .height = .{ .fixed = 28 }, .background = .rgb(0xe2e8f0) }));
}
