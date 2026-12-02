//! `text-align` from a sheet read at run time inherits: a paragraph that
//! sets none takes the alignment of the elements around it, through any
//! depth, and one that sets its own keeps it.

const zui = @import("zui");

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
    {
        const middle = ui.open(.{ .classes = classes(&.{"middle"}) });
        defer ui.close(middle);
        paragraph(ui, &.{"para"}, "Lines inherit the middle.");
        const deeper = ui.open(.{});
        defer ui.close(deeper);
        paragraph(ui, &.{"para"}, "And so, two deep.");
    }
    {
        const end = ui.open(.{ .classes = classes(&.{"end"}) });
        defer ui.close(end);
        paragraph(ui, &.{"para"}, "Lines inherit the end.");
        paragraph(ui, &.{ "para", "start" }, "This one keeps the start.");
    }
    paragraph(ui, &.{"para"}, "Lines at the start.");
}
