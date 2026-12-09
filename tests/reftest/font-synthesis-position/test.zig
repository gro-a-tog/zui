//! Superscripts and subscripts made up for a run that has a character the
//! font has none of: capitals in Inter, and a letter in Roboto.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("Roboto-Subset.ttf") }};

pub const known_difference = "WebKitGTK 2.54 makes up no superscript or subscript: it shapes the run with the font's sups or subs, so each character the font has one of shows it and each other stays on the baseline at full size, where css-fonts-4 6.5 asks that the position of the whole run be made up, and zui draws the run's plain glyphs at 82% of the size, 0.34em up or 0.2em down.";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, &.{"super"}, "Area 51");
    paragraph(ui, &.{"sub"}, "Area 51");
    paragraph(ui, &.{ "roboto", "super" }, "x2 10");
    paragraph(ui, &.{"roboto"}, "x2 10");
}
