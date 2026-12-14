//! `hyphenate-limit-chars` keeps a short word whole and keeps a break away
//! from a word's ends: by its initial value, with a word of at least 12
//! letters, and with four letters before a break and four after it
//! (css-text-4 §6.3). The reference holds a soft hyphen at each place the
//! patterns of American English give within the limits, and this text
//! holds none.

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

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}), .attributes = lang("en-US") });
    defer ui.close(column);
    paragraph(ui, classes(&.{"line"}), &.{}, "An extraordinary hyphenation.");
    paragraph(ui, classes(&.{ "line", "word" }), &.{}, "An extraordinary hyphenation.");
    paragraph(ui, classes(&.{ "line", "tight" }), &.{}, "A hyphenation.");
    paragraph(ui, classes(&.{ "line", "tight", "edges" }), &.{}, "A hyphenation.");
}
