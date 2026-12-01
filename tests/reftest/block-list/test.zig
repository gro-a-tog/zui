//! The list of CSS 2.2 section 8.1's example of margins, padding and
//! borders, with each item's line of text drawn as a box 16 high: the
//! list's margin of 12 and padding of 3, the items' margins of 12, which
//! collapse between them, and their padding of 12 on every side but the
//! right. The second item has the example's border, solid.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    const list = ui.open(.{ .display = .block, .margin = .all(12), .padding = .all(3), .background = .rgb(0xfde047) });
    defer ui.close(list);
    for ([_]f32{ 0, 3 }, 0..) |border, index| {
        const item = ui.open(.{
            .id = .index(index),
            .display = .block,
            .margin = .all(12),
            .padding = .{ .top = 12, .bottom = 12, .left = 12 },
            .border = .{ .widths = .all(border), .color = .rgb(0x84cc16) },
            .background = .rgb(0x2563eb),
        });
        defer ui.close(item);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 16 }, .background = .rgb(0xbfdbfe) }));
    }
}
