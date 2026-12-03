//! The first line of a block that starts with a paragraph is the first
//! line of that paragraph, from a sheet read at run time.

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
    const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
    defer ui.close(outer);
    {
        const p = ui.openParagraph(.{}, .{});
        defer ui.closeParagraph(p);
        ui.write("The first line of the block is the first line of the paragraph inside it, and no other.", .{});
    }
    const p = ui.openParagraph(.{ .classes = classes(&.{"gap"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("The second paragraph of the block keeps the color of the block on every line.", .{});
}
