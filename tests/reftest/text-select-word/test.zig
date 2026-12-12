//! A double click on a word of a paragraph selects the word, which paints
//! as the sheet's `::selection` rule for the paragraph says: its
//! background behind the word, and the word in its color.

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
    paragraph(ui, "A double click selects the word under the pointer, and nothing else of the paragraph.");
    paragraph(ui, "This paragraph stays as it was.");
}

fn paragraph(ui: *zui.Ui, bytes: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(bytes, .{});
}
