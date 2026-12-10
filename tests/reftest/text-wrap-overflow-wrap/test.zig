//! `overflow-wrap: anywhere` against `break-word` in a flex item that
//! holds a word longer than its row: both break a word that does not fit,
//! but only `anywhere` counts its breaks in the min-content width, so only
//! its item shrinks to the row and wraps the word, where the item under
//! `break-word` keeps the word's width and runs past the row
//! (css-text-3 §5.5). The items are blocks, since zui gives a paragraph in
//! a column that aligns its items to the start its widest row, where CSS
//! fits it to the column.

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
    inline for (.{ "anywhere", "break-word" }) |name| {
        const row = ui.open(.{ .classes = classes(&.{ "row", name }) });
        defer ui.close(row);
        const item = ui.open(.{ .classes = classes(&.{"item"}) });
        defer ui.close(item);
        paragraph(ui, &.{}, "Floccinaucinihilipilification");
    }
}
