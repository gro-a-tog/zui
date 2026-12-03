//! A first letter that floats, as a drop cap beside the first lines of its
//! paragraph, from a sheet read at run time.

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
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Once a drop cap floats, the lines of its paragraph go around it, three of them beside the letter, and the rest of the text runs under it as far as the paragraph goes.", .{});
}
