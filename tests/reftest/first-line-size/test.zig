//! A larger size and a heavier weight on the first line of a paragraph,
//! from a sheet read at run time, which move where the first line breaks.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    paragraph(ui, classes(&.{ "para", "big" }), "A larger first line breaks sooner than the lines after it, which keep the size of the paragraph.");
    paragraph(ui, classes(&.{ "para", "bold" }), "A bold first line takes more room, so its break falls earlier than it would in the regular weight.");
}

fn paragraph(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const p = ui.openParagraph(.{ .classes = names }, .{});
    defer ui.closeParagraph(p);
    ui.write(bytes, .{});
}
