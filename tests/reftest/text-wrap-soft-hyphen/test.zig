//! A soft hyphen breaks a word and shows a hyphen at the end of its row
//! under `hyphens: manual` and `auto`, which zui reads as `manual`, and
//! breaks nothing under `none` (css-text-3 §5.4).

const zui = @import("zui");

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
    paragraph(ui, classes(&.{ "line", "manual" }), "Extra\u{ad}ordinary hyphen\u{ad}ation");
    paragraph(ui, classes(&.{ "line", "none" }), "Extra\u{ad}ordinary hyphen\u{ad}ation");
}
