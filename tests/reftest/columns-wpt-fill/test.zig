//! Columns of a given height that fill one after the other, more of them than
//! the container declares, whose rules go on past its edge (css-multicol-1 §7.1
//! and §8.2).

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
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const text_1 = ui.openParagraph(.{ .classes = classes(&.{"fill"}) }, .{});
        defer ui.closeParagraph(text_1);
        ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays", .{});
    }
    {
        const text_2 = ui.openParagraph(.{ .classes = classes(&.{"short"}) }, .{});
        defer ui.closeParagraph(text_2);
        ui.write("A column ends where its height does, and the next line starts again at the top of the ", .{});
    }
    {
        const text_3 = ui.openParagraph(.{ .classes = classes(&.{"balanced"}) }, .{});
        defer ui.closeParagraph(text_3);
        ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays", .{});
    }
}
