//! Only the rows of a text of `line-height: normal` that a fallback face
//! draws in grow to hold that face's ascent and descent with half its line
//! gap above and below, as CSS 2.2 §10.8 builds each line box from the
//! fonts on it and WebKitGTK grows only those rows: a text declared in Zig,
//! which wraps by default, with ideographs on its first row and Latin on
//! the rows after, and one with them on its last row.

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

fn text(ui: *zui.Ui, words: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{"line"}) });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    text(ui, "漢字 first, then Latin words on rows of Inter");
    text(ui, "Latin words on rows of Inter, then 漢字");
}
