//! The shaded border styles: groove, ridge, inset and outset, in a mid
//! color, a dark one and a light one, which WebKit's
//! `calculateBorderStyleColor` shades differently.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    declareFirst(ui);
    declareSecond(ui);
}

fn declareFirst(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(row);
    for ([_]zui.style.BorderStyle{ .groove, .ridge, .inset, .outset }) |s| box(ui, 80, 60, .rgb(0xffffff), .{ .widths = .all(8), .color = .rgb(0x3b82f6), .styles = .all(s) });
}

fn declareSecond(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(row);
    box(ui, 80, 60, .rgb(0xffffff), .{ .widths = .all(6), .color = .rgb(0x000000), .styles = .all(.inset) });
    box(ui, 80, 60, .rgb(0xffffff), .{ .widths = .all(6), .color = .rgb(0x000000), .styles = .all(.outset) });
    box(ui, 80, 60, .rgb(0xffffff), .{ .widths = .all(6), .color = .rgb(0xf8f8f8), .styles = .all(.inset) });
    box(ui, 80, 60, .rgb(0xffffff), .{ .widths = .all(6), .color = .rgb(0x808080), .styles = .all(.groove) });
}

fn box(ui: *zui.Ui, w: f32, h: f32, background: zui.geometry.Color, border: zui.style.Border) void {
    ui.close(ui.open(.{ .width = .{ .fixed = w }, .height = .{ .fixed = h }, .background = background, .border = border }));
}
