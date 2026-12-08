//! Small capitals from a sheet read at run time, by `font-variant-caps`,
//! by the `font-variant` shorthand, and by `font-feature-settings` naming
//! the same features, in Roboto, which has small capitals of its own.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Roboto-Subset.ttf", .bytes = @embedFile("Roboto-Subset.ttf") }};

pub const known_difference = "WebKitGTK 2.54 makes small capitals from capitals at 70% of the size though Roboto has its own, as the lines that name smcp and c2sc in font-feature-settings show, where zui takes the font's own small capitals, as css-fonts-4 6.3 asks of a font that has them.";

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
    paragraph(ui, "small-caps", "Small Capitals 1170");
    paragraph(ui, "smcp", "Small Capitals 1170");
    paragraph(ui, "all-small-caps", "All Small Capitals");
    paragraph(ui, "c2sc", "All Small Capitals");
    paragraph(ui, "shorthand", "Shorthand 0123456789");
}
