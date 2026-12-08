//! Each style of an underline, a double line through, and dots and dashes
//! at a size where they are two pixels thick.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(12), .gap = 10 });
    defer ui.close(column);
    line(ui, .underline, .{}, "A solid underline");
    line(ui, .{ .line = .{ .underline = true }, .style = .double }, .{}, "A double underline");
    line(ui, .{ .line = .{ .underline = true }, .style = .dotted }, .{}, "A dotted underline");
    line(ui, .{ .line = .{ .underline = true }, .style = .dashed }, .{}, "A dashed underline");
    line(ui, .{ .line = .{ .underline = true }, .style = .wavy, .color = .rgb(0xdc2626) }, .{}, "A wavy red underline");
    line(ui, .{ .line = .{ .line_through = true }, .style = .double }, .{ .size = 20 }, "Double through, at twenty");
    line(ui, .{ .line = .{ .underline = true }, .style = .dotted }, .{ .size = 32 }, "Dots at 32");
    line(ui, .{ .line = .{ .underline = true }, .style = .dashed }, .{ .size = 32, .color = .rgb(0x14532d) }, "Dashes at 32");
}

fn line(ui: *zui.Ui, decoration: zui.style.TextDecoration, look: zui.style.Inherited, bytes: []const u8) void {
    const box = ui.open(.{});
    defer ui.close(box);
    ui.styleText(look);
    ui.decorateText(decoration);
    ui.write(bytes, .{});
}
