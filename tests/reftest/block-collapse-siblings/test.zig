//! Vertical margins between siblings collapse into one, as CSS 2.2 section
//! 8.3.1 sums positive and negative margins. The container is a flex item,
//! so the last margin stays inside it.

const zui = @import("zui");

fn bar(ui: *zui.Ui, top: zui.style.Length, bottom: zui.style.Length, width: zui.style.Sizing, color: u24) void {
    ui.close(ui.open(.{ .display = .block, .width = width, .height = .{ .fixed = 10 }, .margin = .{ .top = top, .bottom = bottom }, .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .block, .width = .{ .fixed = 300 }, .background = .rgb(0xe5e7eb) });
    defer ui.close(outer);
    bar(ui, .zero, .{ .fixed = 20 }, .auto, 0xfca5a5);
    bar(ui, .{ .fixed = 10 }, .{ .fixed = 15 }, .auto, 0xfdba74);
    bar(ui, .{ .fixed = 30 }, .zero, .auto, 0xfde68a);
    bar(ui, .{ .fixed = -5 }, .{ .fixed = 20 }, .auto, 0x86efac);
    bar(ui, .{ .fixed = -8 }, .zero, .auto, 0x93c5fd);
    bar(ui, .zero, .{ .fixed = -10 }, .auto, 0xc4b5fd);
    bar(ui, .{ .fixed = -4 }, .zero, .{ .fixed = 200 }, 0xf9a8d4);
    bar(ui, .{ .percent = 0.1 }, .zero, .auto, 0xd9f99d);
    bar(ui, .{ .fixed = 12 }, .{ .fixed = 7 }, .auto, 0x0f766e);
}
