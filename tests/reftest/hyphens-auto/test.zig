//! `hyphens: auto` breaks a word at the end of a row where the patterns of
//! its language allow and shows a hyphen there, in a paragraph and in a
//! text that is none, and `manual` breaks none without a soft hyphen
//! (css-text-4 §6.1). The reference holds a soft hyphen at each place the
//! patterns of American English give, and this text holds none.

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
    paragraph(ui, classes(&.{ "line", "auto" }), &.{}, "An extraordinary hyphenation of democracy.");
    paragraph(ui, classes(&.{ "line", "manual" }), &.{}, "An extraordinary hyphenation of democracy.");
    line(ui, classes(&.{ "line", "leaf", "auto" }), "An extraordinary hyphenation.");
}
