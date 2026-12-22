//! Small capitals made up from Inter's capitals, which has no `smcp`, by
//! `font-variant-caps` and its shorthand, and turned off by
//! `font-synthesis`.

const zui = @import("zui");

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
    paragraph(ui, "all-small-caps", "Shrunken");
    paragraph(ui, "petite-caps", "Petite Capitals");
    paragraph(ui, "all-petite-caps", "Petite");
    paragraph(ui, "shorthand", "From the Shorthand");
    paragraph(ui, "none", "None Made Up");
}
