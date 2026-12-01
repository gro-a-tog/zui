//! Three fixed boxes in a row, four pixels apart, and a line of text below.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .gap = 4, .padding = .all(10) });
    for (0..3) |index| {
        const box = ui.open(.{ .id = .index(index), .width = .{ .fixed = 40 }, .height = .{ .fixed = 30 }, .background = .rgb(0x3b82f6) });
        ui.close(box);
    }
    ui.close(row);

    const line = ui.open(.{ .padding = .all(10) });
    defer ui.close(line);
    ui.write("Hello Inter", .{ .size = 16, .color = .rgb(0x111827) });
}
