//! A family of two faces by `unicode-range`, from a sheet read at run
//! time: each character comes from the face whose range holds it, where
//! two ranges overlap the face declared last draws, and a value that does
//! not read leaves its face every character.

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
    paragraph(ui, &.{"inter"}, "Inter alone, GRAY quay 1749");
    paragraph(ui, &.{"split"}, "Split GRAY quay 1749 RaRbRg");
    paragraph(ui, &.{"over"}, "Over GRAY quay 1749 RaRbRg");
    paragraph(ui, &.{"whole"}, "Whole GRAY quay 1749 RaRbRg");
    paragraph(ui, &.{ "split", "big" }, "QUARTZ jugs, 60 Days");
}
