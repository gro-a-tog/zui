//! A font's features from a sheet read at run time: ligatures on and off,
//! figures in old style and of one width, the features a
//! `font-feature-settings` names and the `font-variant` shorthand, and a
//! letter spacing that turns the optional ligatures off. Small capitals
//! have a page of their own, font-variant-caps.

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

fn paragraph(ui: *zui.Ui, comptime class: []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{class}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, "ligatures", "office fluffy fish 1170");
    paragraph(ui, "no-ligatures", "office fluffy fish 1170");
    paragraph(ui, "old-style", "Old style 0123456789");
    paragraph(ui, "tabular", "Tabular 1111 and 7070");
    paragraph(ui, "spaced", "office fluffy fish");
    paragraph(ui, "settings", "office fluffy fish");
    paragraph(ui, "shorthand", "Shorthand office 0123456789");
}
