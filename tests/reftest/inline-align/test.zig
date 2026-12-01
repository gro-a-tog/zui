//! `text-align` at the start, in the middle and at the end: each line of a
//! paragraph moves within its width, and the lines break where they would
//! anyway.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 8 });
    defer ui.close(column);
    for ([_]zui.paragraph.TextAlign{ .start, .center, .end }, 0..) |value, index| {
        const p = ui.openParagraph(.{ .id = .index(index), .width = .{ .fixed = 200 }, .padding = .all(4), .background = .rgb(0xf1f5f9) }, .{ .text_align = value });
        defer ui.closeParagraph(p);
        ui.write("Lines of a paragraph sit at the start, the middle or the end of its width.", .{});
    }
}
