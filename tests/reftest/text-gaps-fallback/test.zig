//! A row of `line-height: normal` that a fallback face draws part of grows
//! to that face's ascent, descent and line gap, as CSS 2.2 §10.8 builds a
//! line box from every font in it and WebKitGTK grows it.

const zui = @import("zui");

/// The ideographs need a face Inter lacks, which both sides take from the
/// machine's fonts.
pub const system_fonts = true;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"line"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "Latin words only, on rows of Inter.");
    {
        const box = ui.open(.{ .classes = classes(&.{"line"}) });
        defer ui.close(box);
        ui.write("A text of 漢字", .{});
    }
    paragraph(ui, "A paragraph with 漢字 in a row of it and Latin after");
}
