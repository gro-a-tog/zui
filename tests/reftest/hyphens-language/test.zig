//! `hyphens: auto` breaks a word by the patterns of the language its
//! nearest `lang` names: British English handed down from the column,
//! American English by the paragraph's own, and no break in a language
//! zui holds no patterns for (css-text-4 §6.1). The reference holds a soft
//! hyphen at each place the patterns give, and this text holds none where
//! the build holds those patterns.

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

/// The text of a paragraph in the language `tag`. `marked` holds a soft
/// hyphen at each place the patterns of `tag` give, as the reference
/// does. A build that holds those patterns gets the text without them,
/// and its patterns find the places. A build that lacks them, such as one
/// with `-Dhyphenation=`, gets the text as the reference has it, whose
/// words break only at their soft hyphens, and draws the same page.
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
    const column = ui.open(.{ .classes = classes(&.{"column"}), .attributes = lang("en-GB") });
    defer ui.close(column);
    paragraph(ui, classes(&.{"line"}), &.{}, textFor("en-GB", "A demo\u{ad}cracy of rep\u{ad}res\u{ad}ent\u{ad}a\u{ad}tion."));
    paragraph(ui, classes(&.{"line"}), lang("en-US"), textFor("en-US", "A democ\u{ad}racy of rep\u{ad}re\u{ad}sen\u{ad}ta\u{ad}tion."));
    paragraph(ui, classes(&.{"line"}), lang("tlh"), "A democracy of representation.");
}
