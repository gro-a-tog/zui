//! Small capitals that a face lacks, made up from its capitals at a smaller
//! size, in Inter, which has no `smcp`: `small-caps`, `all-small-caps`,
//! petite capitals that fall back on them, the `font-variant` shorthand,
//! and a `font-synthesis` that turns them off.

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
