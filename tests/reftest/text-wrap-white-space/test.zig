//! The five keywords of `white-space` from a sheet read at run time: a
//! tab, a run of spaces and a line feed in each paragraph, which `normal`
//! and `nowrap` collapse, `pre` keeps on rows that run past the edge,
//! `pre-wrap` keeps and wraps, and `pre-line` collapses but for the line
//! feed (css-text-4 §4.2).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "line", "normal" }), "Tab\there,   three spaces\nand a line feed after them.");
    paragraph(ui, classes(&.{ "line", "pre" }), "Tab\there,   three spaces\nand a line feed after them.");
    paragraph(ui, classes(&.{ "line", "pre-wrap" }), "Tab\there,   three spaces\nand a line feed after them.");
    paragraph(ui, classes(&.{ "line", "pre-line" }), "Tab\there,   three spaces\nand a line feed after them.");
    paragraph(ui, classes(&.{ "line", "nowrap" }), "Tab\there,   three spaces\nand a line feed after them.");
}
