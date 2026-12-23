//! A modal dialog wider and higher than the window, which its look bounds
//! by the window.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const dialog = ui.openModal(.{}, .{ .name = "Every key" });
    defer ui.close(dialog.node);
    for (0..8) |i| ui.close(ui.open(.{
        .id = .index(i),
        .width = .{ .fixed = if (i % 2 == 0) 468 else 200 },
        .height = .{ .fixed = 40 },
        .background = .rgb(if (i % 2 == 0) 0x93c5fd else 0x86efac),
    }));
}
