//! `hyphens: auto` breaks a word by the patterns of the language its
//! nearest `lang` names: British English handed down from the column,
//! American English by the paragraph's own, and no break in a language
//! zui holds no patterns for (css-text-4 §6.1). The reference holds a soft
//! hyphen at each place the patterns give, and this text holds none.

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
    const column = ui.open(.{ .classes = classes(&.{"column"}), .attributes = lang("en-GB") });
    defer ui.close(column);
    paragraph(ui, classes(&.{"line"}), &.{}, "A democracy of representation.");
    paragraph(ui, classes(&.{"line"}), lang("en-US"), "A democracy of representation.");
    paragraph(ui, classes(&.{"line"}), lang("tlh"), "A democracy of representation.");
}
