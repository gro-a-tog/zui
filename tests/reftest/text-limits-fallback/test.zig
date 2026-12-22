//! Only the rows of a text of `line-height: normal` that a fallback face
//! draws in grow to that face's height (CSS 2.2 §10.8), as WebKitGTK grows
//! them.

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
