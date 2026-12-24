//! Columns by their count and by their width, balanced, with a gap and a rule
//! between them (css-multicol-1 §3, §4 and §7).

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
        const text_1 = ui.openParagraph(.{ .classes = classes(&.{"count"}) }, .{});
        defer ui.closeParagraph(text_1);
        ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays easy to read in a wide window.", .{});
    }
    {
        const text_2 = ui.openParagraph(.{ .classes = classes(&.{"width"}) }, .{});
        defer ui.closeParagraph(text_2);
        ui.write("A column ends where its height does, and the next line starts again at the top of the column after it, so that a long text stays easy to read in a wide window.", .{});
    }
}
