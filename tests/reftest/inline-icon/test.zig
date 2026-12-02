//! An icon on the baseline: an atomic inline whose box stands on the line's
//! baseline and makes its line taller than the text alone.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 300 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("An icon ", .{});
        ui.icon(zui.icon.set.plus, .{ .size = 24, .color = .rgb(0x1d4ed8) });
        ui.write(" stands on the baseline of the text around it.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 160 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("It wraps with the words ", .{});
        ui.icon(zui.icon.set.plus, .{ .size = 24, .color = .rgb(0x15803d) });
        ui.write(" as one more of them.", .{});
    }
}
