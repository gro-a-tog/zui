//! The first letter of a paragraph takes the punctuation before and after
//! it, from a sheet read at run time.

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
    paragraph(ui, "“Quoted words,” she said, and the first letter takes the quote mark before it.");
    paragraph(ui, "(A) letter in parentheses takes both of them with it.");
    paragraph(ui, "Plain text starts with one letter alone.");
}

fn paragraph(ui: *zui.Ui, bytes: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(bytes, .{});
}
