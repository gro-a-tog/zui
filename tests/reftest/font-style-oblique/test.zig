//! A family whose `@font-face` rules offer an italic face and an oblique
//! one, which `font-style` chooses between as css-fonts-4 §5.2 matches
//! them, and a family that offers only an oblique face.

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

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, &.{ "slant", "normal" }, "Upright, the upright face");
    paragraph(ui, &.{ "slant", "italic" }, "Italic, the italic face");
    paragraph(ui, &.{ "slant", "oblique-10" }, "Oblique at 10deg, oblique");
    paragraph(ui, &.{ "slant", "oblique-12" }, "Oblique at 12deg, oblique");
    paragraph(ui, &.{ "oblique-only", "italic" }, "Italic, from an oblique face");
}
