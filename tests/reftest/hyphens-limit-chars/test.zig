//! `hyphenate-limit-chars` keeps a short word whole and a break away from a
//! word's ends (css-text-4 §6.3). The reference holds a soft hyphen at each
//! place the patterns of American English give within the limits.

const std = @import("std");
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

/// The text of a paragraph in the language `tag`. A build that holds the
/// patterns of `tag` gets `marked` without its soft hyphens, and one that
/// lacks them, such as one with `-Dhyphenation=`, gets `marked` as it is.
fn textFor(comptime tag: []const u8, comptime marked: []const u8) []const u8 {
    const whole = comptime text: {
        var out: []const u8 = "";
        var rest: []const u8 = marked;
        while (std.mem.find(u8, rest, "\u{ad}")) |at| {
            out = out ++ rest[0..at];
            rest = rest[at + 2 ..];
        }
        break :text out ++ rest;
    };
    // A tag whose own patterns the build lacks falls back to those of
    // its language, which give other places.
    const found = zui.style.text_wrap.hyphenation.Language.of(tag).tag();
    return if (std.ascii.eqlIgnoreCase(found, tag)) whole else marked;
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}), .attributes = lang("en-US") });
    defer ui.close(column);
    paragraph(ui, classes(&.{"line"}), &.{}, textFor("en-US", "An ex\u{ad}tra\u{ad}or\u{ad}di\u{ad}nary hy\u{ad}phen\u{ad}ation."));
    paragraph(ui, classes(&.{ "line", "word" }), &.{}, textFor("en-US", "An ex\u{ad}tra\u{ad}or\u{ad}di\u{ad}nary hyphenation."));
    paragraph(ui, classes(&.{ "line", "tight" }), &.{}, textFor("en-US", "A hy\u{ad}phen\u{ad}ation."));
    paragraph(ui, classes(&.{ "line", "tight", "edges" }), &.{}, textFor("en-US", "A hyphen\u{ad}ation."));
}
