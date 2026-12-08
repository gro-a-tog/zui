//! Two scroll containers scrolled by 40, of which the page's first asks for
//! a stable gutter (css-overflow-4 §3.1). Each holds a box whose right
//! border shows where the content ends. An overlay bar takes no space and
//! a gutter is only for bars that do, so zui has no way to ask for one,
//! and neither side reserves one: the borders stand at the containers'
//! edges, under the bars.

const zui = @import("zui");

pub const known_difference = "WebKitGTK draws its own Adwaita indicator, shorter and outlined in white, while zui's thumb keeps GTK 4's least length; neither reserves a gutter, as .audit/probes/element-state/README.md says.";

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(row);
    for (0..2) |i| {
        const list = ui.open(.{ .id = .index(i), .display = .block, .width = .{ .fixed = 100 }, .height = .{ .fixed = 100 }, .scroll = .vertical, .background = .rgb(0xe5e7eb) });
        defer ui.close(list);
        ui.close(ui.open(.{ .display = .block, .height = .{ .fixed = 300 }, .background = .rgb(0x93c5fd), .border = .{ .widths = .{ .right = 4 }, .color = .rgb(0x1e3a8a) } }));
        ui.scrollTo(list, .{ .y = 40 });
    }
}
