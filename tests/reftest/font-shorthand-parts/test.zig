//! The `font` shorthand of css-fonts-4 §2.7 from a sheet read at run time:
//! each part alone and together, a size and a line height that need the
//! parent's font or the line's own, `larger` and `bolder`, the longhands
//! it resets, and a longhand after it.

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
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", class }) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "size", "Size and family, 20px");
    paragraph(ui, "weight", "Bold at 16px");
    paragraph(ui, "italic", "Italic at 16px");
    paragraph(ui, "all", "Italic 600 at 18px over 30px");
    paragraph(ui, "number", "A line of 14px twice its size");
    paragraph(ui, "percent", "120% of 15px over 1.5");
    paragraph(ui, "em", "1.2em over 1.5em");
    paragraph(ui, "larger", "Bolder and larger");
    paragraph(ui, "reset", "Reset to upright 400");
    paragraph(ui, "after", "Italic, and weight 800 after it");
}
