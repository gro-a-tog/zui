//! Lines of text at several sizes, colors, weights and slants, one under
//! another, each as high as the font's line.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(12), .gap = 6 });
    defer ui.close(column);
    ui.write("Twelve pixels of quiet grey text", .{ .size = 12, .color = .rgb(0x374151) });
    ui.write("Fourteen pixels in black, the default", .{});
    ui.write("Twenty pixels, blue", .{ .size = 20, .color = .rgb(0x1d4ed8) });
    ui.write("Bold at 28", .{ .size = 28, .font = .{ .weight = .bold }, .color = .rgb(0x111827) });
    ui.write("Medium weight, 18", .{ .size = 18, .font = .{ .weight = .medium }, .color = .rgb(0x7c2d12) });
    ui.write("Semibold weight, 18", .{ .size = 18, .font = .{ .weight = .semibold }, .color = .rgb(0x14532d) });
    ui.write("Italic at sixteen", .{ .size = 16, .font = .{ .italic = true }, .color = .rgb(0x581c87) });
}
