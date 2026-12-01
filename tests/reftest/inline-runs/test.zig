//! A sentence with bold and colored runs that wraps: each run keeps its
//! style on every line it reaches, and the lines break as one paragraph.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 220 }, .padding = .all(8), .background = .rgb(0xf1f5f9) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A sentence with ", .{});
        ui.write("bold words", .{ .weight = .bold });
        ui.write(" and ", .{});
        ui.write("a run in red", .{ .color = .rgb(0xdc2626) });
        ui.write(" wraps to its width, and every run keeps its own style on each line.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 160 }, .padding = .all(8), .background = .rgb(0xfef9c3) }, .{});
        defer ui.closeParagraph(p);
        ui.write("One ", .{});
        ui.write("bold", .{ .weight = .bold });
        ui.write(" word, ", .{});
        ui.write("a blue phrase that runs past the end of its line", .{ .color = .rgb(0x2563eb) });
        ui.write(", and the rest.", .{});
    }
}
