//! A paragraph with links in it: inline boxes in another color with a
//! background and padding, in the flow of the text.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    const p = ui.openParagraph(.{ .width = .{ .fixed = 260 }, .padding = .all(8), .background = .rgb(0xf8fafc) }, .{});
    defer ui.closeParagraph(p);
    const link: zui.style.Box = .{ .background = .rgb(0xdbeafe), .padding = .symmetric(3, 1) };
    ui.write("Read ", .{});
    {
        const span = ui.open(link);
        defer ui.close(span);
        ui.styleText(.{ .color = .rgb(0x1d4ed8) });
        ui.write("the guide to paragraphs", .{});
    }
    ui.write(" before you write one, or ", .{});
    {
        const span = ui.open(link);
        defer ui.close(span);
        ui.styleText(.{ .color = .rgb(0x1d4ed8) });
        ui.write("ask", .{});
    }
    ui.write(".", .{});
}
