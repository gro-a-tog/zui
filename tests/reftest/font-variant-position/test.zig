//! `font-variant-position` in Inter, which has its own superscripts and
//! subscripts for lowercase and digits, and a capital that `font-synthesis`
//! keeps from being made up.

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
    paragraph(ui, "plain", "x2 area 51");
    paragraph(ui, "super", "x2 area 51");
    paragraph(ui, "sub", "x2 area 51");
    paragraph(ui, "kept", "Area 51");
    paragraph(ui, "shorthand", "x2 area 51");
}
