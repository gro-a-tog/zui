//! The pointer rests on the second line of a link that wraps, an inline box
//! split across two lines. The box has a fragment on each line (css-break-3
//! section 5.4), and the pointer on either one hovers it, so its look gives
//! both fragments its background and its text its color.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 10 });
    defer ui.close(column);
    const p = ui.openParagraph(.{ .width = .{ .fixed = 200 }, .padding = .all(8), .background = .rgb(0xf8fafc) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Read ", .{});
    {
        const span = ui.open(.{
            .background = .rgb(0xdbeafe),
            .padding = .symmetric(3, 0),
            .hover = .{ .background = .rgb(0xfde68a), .color = .rgb(0xb91c1c) },
        });
        defer ui.close(span);
        ui.styleText(.{ .color = .rgb(0x1d4ed8) });
        ui.write("the guide to paragraphs before you write", .{});
    }
    ui.write(" one, or ask.", .{});
}
