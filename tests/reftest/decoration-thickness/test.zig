//! Thicknesses as lengths, as a share of the font size and from the font,
//! an underline moved down by an offset and below the descenders, and a
//! thick overline and line through.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(12), .gap = 10 });
    defer ui.close(column);
    line(ui, .{ .line = .{ .underline = true }, .thickness = .{ .length = 3 } }, .{}, "Three pixels thick");
    line(ui, .{ .line = .{ .underline = true }, .thickness = .{ .length = 3 }, .underline_offset = .{ .length = 4 } }, .{}, "Three thick, four below the baseline");
    line(ui, .{ .line = .{ .underline = true }, .thickness = .{ .percent = 0.2 } }, .{ .size = 20 }, "A fifth of the font size");
    line(ui, .{ .line = .{ .underline = true }, .underline_position = .under }, .{}, "Under the descenders: gjpqy");
    line(ui, .{ .line = .{ .overline = true }, .thickness = .{ .length = 3 } }, .{}, "A thick overline");
    line(ui, .{ .line = .{ .line_through = true }, .thickness = .{ .length = 6 } }, .{ .color = .rgb(0x1d4ed8), .size = 20 }, "A thick line through");
    line(ui, .{ .line = .{ .underline = true }, .thickness = .from_font, .underline_position = .from_font }, .{}, "From the font's own metrics");
}

fn line(ui: *zui.Ui, decoration: zui.style.TextDecoration, look: zui.style.Inherited, bytes: []const u8) void {
    const box = ui.open(.{});
    defer ui.close(box);
    ui.styleText(look);
    ui.decorateText(decoration);
    ui.write(bytes, .{});
}
