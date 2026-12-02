//! Justified text: every line but the last shares the room it leaves among
//! its word separators, so both edges are straight, and the last line
//! stays at the start.

const zui = @import("zui");

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .padding = .all(10), .gap = 8 });
    defer ui.close(column);
    const p = ui.openParagraph(.{ .width = .{ .fixed = 230 }, .padding = .all(6), .background = .rgb(0xf1f5f9) }, .{ .text_align = .justify });
    defer ui.closeParagraph(p);
    ui.write("Justified text spreads the room that each line leaves among ", .{});
    ui.write("the spaces", .{ .weight = .bold });
    ui.write(" between its words, so that both edges are straight, and its last line stays at the start.", .{});
}
