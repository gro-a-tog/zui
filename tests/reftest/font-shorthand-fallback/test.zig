//! Families loaded with `@font-face`, none with "水", fall back to the
//! system's font after the list (css-fonts-4 §5). System fonts stay on so
//! that both sides find the same installed face.

const zui = @import("zui");

pub const system_fonts = true;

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
    paragraph(ui, "one", "Water 水 in Loaded");
    paragraph(ui, "two", "Water 水 in Other");
    paragraph(ui, "own", "Water 水 in sans-serif");
}
