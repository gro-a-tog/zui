//! A click on a paragraph of `user-select: all` selects all of it, on each
//! of its rows, which paints as the sheet's `::selection` rule for it
//! says, and leaves the paragraph after it alone.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "para", "whole" }), "A click selects all of an element that is selected whole, on every row it has.");
    paragraph(ui, classes(&.{"para"}), "This paragraph stays as it was.");
}

fn paragraph(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const p = ui.openParagraph(.{ .classes = names }, .{});
    defer ui.closeParagraph(p);
    ui.write(bytes, .{});
}
