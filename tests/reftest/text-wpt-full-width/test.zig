//! `text-transform: full-width` shows each letter, digit and space in its full-width
//! form (css-text-3 §2.1).

const zui = @import("zui");

pub const system_fonts = true;

pub const known_difference = "WebKitGTK reads no full-width in text-transform and shows the letters as they are";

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
    paragraph(ui, classes(&.{"line"}), "Wide 123!");
}
