//! The spacing, the case and the family on `::first-line` and
//! `::first-letter`, from a sheet read at run time: a first line in letter
//! spacing, a first letter in another family, and both on one paragraph
//! with a letter that floats. A first line in capitals has its own page.

const zui = @import("zui");

/// The first letters take the machine's serif, which both sides find
/// among the machine's fonts.
pub const system_fonts = true;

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
    paragraph(ui, "lead", "The first line of this paragraph is spaced apart, and the lines after it are not.");
    paragraph(ui, "drop", "Once a first letter takes a family of its own, it stands in that face at the start of the line.");
    paragraph(ui, "both", "Words on this first line stand wider apart in bold, beside a first letter that floats in serif.");
}
