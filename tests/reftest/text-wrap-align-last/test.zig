//! `text-align-last` aligns the last row of a justified paragraph, which
//! `text-align: justify` leaves at the start (css-text-3 §7.2).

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
    paragraph(ui, classes(&.{"line"}), "The rows of this paragraph stretch to both edges, and its last row goes where the sheet says.");
    paragraph(ui, classes(&.{ "line", "center" }), "The rows of this paragraph stretch to both edges, and its last row goes where the sheet says.");
    paragraph(ui, classes(&.{ "line", "end" }), "The rows of this paragraph stretch to both edges, and its last row goes where the sheet says.");
}
