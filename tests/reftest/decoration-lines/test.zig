//! The three lines of a decoration, one at a time and all at once, at
//! three sizes, and one in a color of its own.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(12), .gap = 8 });
    defer ui.close(column);
    line(ui, .underline, .{}, "An underline below the baseline");
    line(ui, .overline, .{}, "An overline at the top of the ascent");
    line(ui, .line_through, .{}, "A line through, as deleted text draws");
    line(ui, .{ .line = .{ .underline = true, .overline = true, .line_through = true } }, .{ .color = .rgb(0x1d4ed8) }, "All three at once, in blue");
    line(ui, .underline, .{ .size = 20, .color = .rgb(0x7c2d12) }, "Twenty pixels, underlined");
    line(ui, .line_through, .{ .size = 17 }, "Seventeen pixels, struck");
    line(ui, .{ .line = .{ .underline = true }, .color = .rgb(0xdc2626) }, .{}, "A red underline under black text");
}

fn line(ui: *zui.Ui, decoration: zui.style.TextDecoration, look: zui.style.Inherited, bytes: []const u8) void {
    const box = ui.open(.{});
    defer ui.close(box);
    ui.styleText(look);
    ui.decorateText(decoration);
    ui.write(bytes, .{});
}
