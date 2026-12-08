//! Faces made from a family of one regular face, from a sheet read at run
//! time: a bold weight emboldens it and an italic or oblique style slants
//! it, as WebKit makes them, and `font-synthesis: none` makes neither.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("Roboto-Subset.ttf") }};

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
    paragraph(ui, "regular", "Regular, as the face is");
    paragraph(ui, "bold", "Bold, made by emboldening");
    paragraph(ui, "italic", "Italic, made by slanting");
    paragraph(ui, "oblique", "Oblique at twenty degrees");
    paragraph(ui, "both", "Bold and italic, both made");
    paragraph(ui, "none", "Neither, as synthesis is none");
}
