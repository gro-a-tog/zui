//! Two scroll containers scrolled by 40, the first with a red thumb on a
//! yellow track and the second with the platform's colors
//! (css-scrollbars-1 §3). Colors change only how a bar paints, so the rows
//! stand alike in both.

const zui = @import("zui");

pub const known_difference = "WebKitGTK draws its own Adwaita indicator, shorter and outlined in white, while zui's thumb keeps GTK 4's least length, so the red thumb stands longer and a few pixels higher, as .audit/probes/element-state/README.md says.";

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(row);
    for (0..2) |i| {
        const list = ui.open(.{ .id = .index(i), .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .scroll = .vertical, .background = .rgb(0xe5e7eb) });
        defer ui.close(list);
        if (i == 0) ui.styleScrollbar(.{ .thumb = .rgb(0xdc2626), .track = .rgb(0xfde68a) });
        for (0..10) |each| ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 30 }, .background = if (each % 2 == 0) .rgb(0x93c5fd) else .rgb(0xbfdbfe) }));
        ui.scrollTo(list, .{ .y = 40 });
    }
}
