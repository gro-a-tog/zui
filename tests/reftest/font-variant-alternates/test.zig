//! `font-variant-alternates` read against `@font-feature-values`, in
//! Inter, whose style set and character variant change a, 4, 6 and 9, and
//! a list of forty features and one of twenty families.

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
    paragraph(ui, &.{}, "Plain a 469");
    paragraph(ui, &.{"set"}, "Open a 469");
    paragraph(ui, &.{"variant"}, "Storey a 469");
    paragraph(ui, &.{"shorthand"}, "Both a 469");
    paragraph(ui, &.{"unknown"}, "Unknown a 469");
    paragraph(ui, &.{"elsewhere"}, "Elsewhere a 469");
    paragraph(ui, &.{"long"}, "Forty a 469");
    paragraph(ui, &.{"families"}, "Twenty families");
}
