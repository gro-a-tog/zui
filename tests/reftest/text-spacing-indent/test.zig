//! A paragraph's indent, plain, hanging, after each forced break and as a
//! percentage of its width, and tabs in preformatted text that go to stops
//! a number of spaces apart or a length apart, from a sheet read at run
//! time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "first", "The first line of this paragraph starts in by its indent, and the lines after it start at the edge.");
    paragraph(ui, "hanging", "A hanging indent leaves the first line at the edge and moves every line after it in.");
    paragraph(ui, "each", "After each forced break\nthe next line starts in too,\nas the first line does.");
    paragraph(ui, "percent", "A tenth of the width moves this first line in.");
    paragraph(ui, "tabs", "a\tb\tc\nabcde\tf\tg");
    paragraph(ui, "stops", "one\ttwo\tthree\nfour\tfive");
}
