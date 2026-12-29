//! Gradients behind a first letter that floats, a first letter in its line
//! and a first line, from a sheet read at run time.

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
    paragraph(ui, "drop", "Once a drop cap floats, the lines of its paragraph go around it, and the rest of the text runs under it as far as the paragraph goes.");
    paragraph(ui, "inline", "Once a letter stands in its line, its box is as wide as the letter and its padding.");
    paragraph(ui, "line", "Once a line ends, the picture behind it ends with it, and the next line has none.");
    paragraph(ui, "both", "Once a letter has a color of its own, that color covers the picture of its line.");
}

fn paragraph(ui: *zui.Ui, comptime class: []const u8, comptime text: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{ "para", class }) }, .{});
    defer ui.closeParagraph(p);
    ui.write(text, .{});
}
