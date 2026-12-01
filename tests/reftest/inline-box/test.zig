//! Inline boxes with a background across two lines: each line paints its
//! own fragment, with the box's start edge on the first and its end edge on
//! the last, as `box-decoration-break: slice` has it.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 200 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("Some text before ", .{});
        const span = ui.open(.{ .background = .rgb(0xbfdbfe), .padding = .symmetric(6, 2) });
        ui.write("an inline box whose background crosses", .{});
        ui.close(span);
        ui.write(" two lines.", .{});
    }
    {
        const p = ui.openParagraph(.{ .width = .{ .fixed = 180 } }, .{});
        defer ui.closeParagraph(p);
        ui.write("A box ", .{});
        const span = ui.open(.{
            .background = .rgb(0xfde68a),
            .padding = .symmetric(4, 0),
            .border = .{ .color = .rgb(0xb45309), .widths = .all(1) },
        });
        ui.write("with a border on its first and last fragment", .{});
        ui.close(span);
        ui.write(" and text after it.", .{});
    }
}
