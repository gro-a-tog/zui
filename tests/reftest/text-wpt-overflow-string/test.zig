//! `text-overflow` shows a string of its own where a line is cut, for each side
//! (css-overflow-4 §4).

const zui = @import("zui");

pub const known_difference = "WebKitGTK reads no string in text-overflow and clips the line";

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
    paragraph(ui, classes(&.{ "line", "dash" }), "A line that runs past its box");
    paragraph(ui, classes(&.{ "line", "sides" }), "A line that runs past its box");
}
