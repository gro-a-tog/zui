//! Paragraphs that wrap to the width of their column, with the font's own
//! line height and with one of twenty pixels.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const row = ui.open(.{ .direction = .row, .padding = .all(10), .gap = 10 });
    defer ui.close(row);
    {
        const wide = ui.open(.{ .width = .{ .fixed = 220 }, .padding = .all(8), .background = .rgb(0xf1f5f9) });
        defer ui.close(wide);
        ui.write("A paragraph wraps to the width of its column, at the places where Unicode allows a line to break.", .{
            .size = 13,
            .color = .rgb(0x0f172a),
            .width = .fill,
            .wrap = .words,
        });
    }
    {
        const narrow = ui.open(.{ .width = .{ .fixed = 140 }, .padding = .all(8), .background = .rgb(0xfef2f2) });
        defer ui.close(narrow);
        ui.write("The same rule in a narrower column, with twenty pixels from line to line.", .{
            .size = 13,
            .line_height = 20,
            .color = .rgb(0x7f1d1d),
            .width = .fill,
            .wrap = .words,
        });
    }
}
