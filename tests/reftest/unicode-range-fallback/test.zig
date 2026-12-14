//! A character outside every range of a family, from a sheet read at run
//! time: it takes the next family of the list, though the family's file
//! has it, and so does a character the range names and the file lacks.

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

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, &.{"inter"}, "Inter alone, Gray Quay & Jig @ Rye");
    paragraph(ui, &.{"roboto"}, "Roboto, Gray Quay & Jig @ Rye");
    paragraph(ui, &.{"caps"}, "Caps, Gray Quay & Jig @ Rye");
    paragraph(ui, &.{"late"}, "Late, Gray Quay & Jig @ Rye");
    paragraph(ui, &.{ "caps", "big" }, "QUARTZ Jugs & DAYS");
}
