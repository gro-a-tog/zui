//! A color and a background on the first line of a paragraph, from a sheet
//! read at run time, which recolor that line and lay out nothing again.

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
    paragraph(ui, classes(&.{ "para", "red" }), "The first line of this paragraph is red, and the lines after it keep the color of the paragraph.");
    paragraph(ui, classes(&.{ "para", "marked" }), "A background marks the first line of this paragraph and leaves the rest of it plain.");
}

fn paragraph(ui: *zui.Ui, names: []const zui.Tape.Class, bytes: []const u8) void {
    const p = ui.openParagraph(.{ .classes = names }, .{});
    defer ui.closeParagraph(p);
    ui.write(bytes, .{});
}
