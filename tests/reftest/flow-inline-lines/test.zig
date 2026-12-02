//! An inline box with a background and vertical padding across three
//! lines, from a sheet read at run time. The padding makes each fragment
//! after the first reach into the line above it, and the paragraph paints
//! line by line, each line's fragments and then its glyphs, so a fragment
//! covers the descenders of the line above, as CSS 2.2 Appendix E's step
//! 7.2 orders them.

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
    ui.write("Typing quickly, ", .{});
    {
        const box = ui.open(.{ .classes = classes(&.{"mark"}) });
        defer ui.close(box);
        ui.write("a highlighted phrase with a background goes on across three lines of this narrow paragraph", .{});
    }
    ui.write(" and ends here, gladly.", .{});
}
