//! A float among the runs of a paragraph narrower than its block shrinks to
//! the paragraph's width (CSS 2.2 §10.3.5, §10.1) and goes below the words
//! before it (§9.5.1), from a sheet read at run time.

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
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("Words before ", .{});
    {
        const float = ui.open(.{ .classes = classes(&.{"float"}) });
        defer ui.close(float);
        ui.write("A float whose text is wider than its paragraph wraps inside it.", .{ .wrap = .words });
    }
    ui.write("and words after it.", .{});
}
