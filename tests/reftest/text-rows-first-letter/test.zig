//! A first letter that does not float, with a background, a border,
//! padding and a margin, from a sheet read at run time: an inline box on
//! its line whose edges push the text after it along (css-pseudo-4 §2.2).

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
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Every paragraph here opens on a letter with a box of its own, and the words after it move along by its padding, its border and its margin.", .{});
    }
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "para", "large" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("A larger letter grows its line, and its border stands around the content area of its own font.", .{});
    }
}
