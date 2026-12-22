//! A family list from a sheet read at run time: an unknown first name, a
//! character the first family lacks, and a quoted name. Roboto is cut to
//! lack `&` and `@`, which Inter has.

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
    paragraph(ui, "inter", "Inter alone, fish & chips @ 9");
    paragraph(ui, "missing", "Missing first, so Roboto");
    paragraph(ui, "lacking", "Roboto, fish & chips @ 9");
    paragraph(ui, "quoted", "Quoted Roboto, then Inter");
}
