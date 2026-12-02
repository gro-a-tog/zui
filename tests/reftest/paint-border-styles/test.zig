//! Border styles: dashed, dotted and double, each on square corners, and a
//! dashed side beside solid ones. WebKit lays a straight side's dashes with
//! a whole dash at each corner, which `software/Renderer.zig` follows.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    declareFirst(ui);
    declareSecond(ui);
}

fn declareFirst(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
    defer ui.close(row);
    box(ui, 100, 60, .rgb(0xfef9c3), .{ .widths = .all(4), .color = .rgb(0xb91c1c), .styles = .all(.dashed) });
    box(ui, 80, 60, .rgb(0xe0f2fe), .{ .widths = .all(3), .color = .rgb(0x1d4ed8), .styles = .all(.dotted) });
    box(ui, 80, 60, .rgb(0xffffff), .{ .widths = .all(9), .color = .rgb(0x166534), .styles = .all(.double) });
}

fn declareSecond(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 12 });
    defer ui.close(row);
    box(ui, 120, 50, .rgb(0xf3e8ff), .{ .widths = .all(6), .color = .rgb(0x7e22ce), .styles = .{ .top = .dashed, .bottom = .dotted } });
    box(ui, 60, 60, .rgb(0xffffff), .{ .widths = .all(2), .color = .rgb(0x000000), .styles = .all(.dashed) });
}

fn box(ui: *zui.Ui, w: f32, h: f32, background: zui.geometry.Color, border: zui.style.Border) void {
    ui.close(ui.open(.{ .width = .{ .fixed = w }, .height = .{ .fixed = h }, .background = background, .border = border }));
}
