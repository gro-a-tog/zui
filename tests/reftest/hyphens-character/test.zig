//! `hyphenate-character` names the string a row shows where a word breaks:
//! one character, two, and none at all, in a paragraph and in a text that
//! is none (css-text-4 §6.2). The reference holds a soft hyphen at each
//! place the patterns of American English give, and this text holds none.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn lang(comptime tag: []const u8) []const zui.style.Attribute {
    return comptime &.{.{ .name = .named("lang"), .value = tag }};
}

fn paragraph(ui: *zui.Ui, comptime class: []const zui.Tape.Class, attributes: []const zui.style.Attribute, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = class, .attributes = attributes }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn line(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const box = ui.open(.{ .classes = class });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}), .attributes = lang("en-US") });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "line", "equals" }), &.{}, "An extraordinary hyphenation.");
    paragraph(ui, classes(&.{ "line", "tilde" }), &.{}, "An extraordinary hyphenation.");
    paragraph(ui, classes(&.{ "line", "empty" }), &.{}, "An extraordinary hyphenation.");
    line(ui, classes(&.{ "line", "leaf", "equals" }), "An extraordinary hyphenation.");
}
