//! `word-break: keep-all` keeps a run of ideographs on one row, which
//! `normal` breaks between any two of them (css-text-3 §5.2).

const zui = @import("zui");

/// The ideographs need a face Inter lacks, which both sides take from the
/// machine's fonts. The rows set their height, since WebKit grows a row of
/// `line-height: normal` to that face's height and zui keeps Inter's.
pub const system_fonts = true;

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{"line"}), "日本語の文章は改行する 漢字");
    paragraph(ui, classes(&.{ "line", "keep" }), "日本語の文章は改行する 漢字");
}
