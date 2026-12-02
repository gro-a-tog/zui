//! Left and right floats stacking: each goes no higher than the one before
//! it, as high as the room beside the floats of its whole height holds it,
//! and then as far to its side as it goes; a float with no room beside the
//! others goes down to where the first of them ends; and the paragraph after
//! them wraps around all of them (CSS 2.2 section 9.5.1, rules 2, 3, 5, 8
//! and 9).

const zui = @import("zui");

fn float(ui: *zui.Ui, side: zui.style.Float, width: f32, height: f32, color: u24) void {
    ui.close(ui.open(.{ .float = side, .width = .{ .fixed = width }, .height = .{ .fixed = height }, .background = .rgb(color) }));
}

pub fn declare(ui: *zui.Ui) void {
    const outer = ui.open(.{ .display = .flow_root, .width = .{ .fixed = 300 }, .padding = .all(10), .background = .rgb(0xf1f5f9) });
    defer ui.close(outer);
    float(ui, .left, 70, 40, 0x3b82f6);
    float(ui, .left, 70, 20, 0x60a5fa);
    float(ui, .right, 50, 30, 0xf59e0b);
    float(ui, .right, 50, 15, 0xfbbf24);
    float(ui, .left, 70, 20, 0x93c5fd);
    float(ui, .right, 120, 10, 0xd97706);
    float(ui, .left, 150, 25, 0x1d4ed8);
    const p = ui.openParagraph(.{}, .{});
    defer ui.closeParagraph(p);
    ui.write("Floats stack beside each other, and each goes as high as it fits and then as far to its side as it can.", .{});
}
