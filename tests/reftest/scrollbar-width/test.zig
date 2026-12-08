//! Three scroll containers scrolled by 40, whose bars are of the platform's
//! width, thin, and none (css-scrollbars-1 §2). Overlay bars take no space,
//! so the rows fill each container whatever its bar's width, and the third
//! still scrolls with no bar.

const zui = @import("zui");

pub const known_difference = "WebKitGTK draws its own Adwaita indicator, shorter and outlined in white, and as wide for thin as for auto, while zui's thumb keeps GTK 4's least length and a thinner bar for thin, as .audit/probes/element-state/README.md says.";

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(row);
    inline for (.{ zui.scrollbar.Width.auto, .thin, .none }, 0..) |width, i| {
        const list = ui.open(.{ .id = .index(i), .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .scroll = .vertical, .background = .rgb(0xe5e7eb) });
        defer ui.close(list);
        ui.styleScrollbar(.{ .width = width });
        for (0..10) |each| ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 30 }, .background = if (each % 2 == 0) .rgb(0x93c5fd) else .rgb(0xbfdbfe) }));
        ui.scrollTo(list, .{ .y = 40 });
    }
}
