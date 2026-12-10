//! `line-clamp: 3` shows the first three rows of a paragraph and ends the
//! third in an ellipsis (css-overflow-4 §4.1). WebKitGTK reads the legacy
//! `-webkit-line-clamp` of a vertical `-webkit-box`, which zui reads as
//! `line-clamp`.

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
    paragraph(ui, classes(&.{ "line", "clamp" }), "This paragraph has more rows than the clamp shows: the first three stay, and the third ends in an ellipsis where the rest are cut.");
}
