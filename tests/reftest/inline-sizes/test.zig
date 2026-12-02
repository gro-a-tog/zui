//! Runs in two sizes on one baseline: a line is as tall as the layout bounds
//! of the runs on it, so a larger run makes its line taller, and so does a
//! run with a larger line height.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 240 }, .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Small words and ", .{});
        ui.write("larger ones", .{ .size = 22 });
        ui.write(" share a baseline, and the ", .{});
        ui.write("taller run", .{ .size = 22 });
        ui.write(" makes its line taller.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 240 }, .background = .rgb(0xecfccb) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A run with ", .{});
        ui.write("thirty pixels", .{ .line_height = 30 });
        ui.write(" from line to line raises the line it is on.", .{});
    }
}
