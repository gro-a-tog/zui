//! The first letter of a paragraph that a `::before` box starts is the
//! first letter of that box's string, from a sheet read at run time.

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
    ui.write("the first letter comes from the string that the sheet puts before this paragraph.", .{});
}
