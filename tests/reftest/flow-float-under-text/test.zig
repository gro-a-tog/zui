//! A float under the start of the next paragraph's lines paints over the
//! blocks' backgrounds and under the text, as CSS 2.2 Appendix E orders
//! steps 4, 5 and 7, from a sheet read at run time.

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
    ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
    const p = ui.openParagraph(.{ .classes = classes(&.{"para"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("The lines beside the float start over its right half, and their text paints over it, while its blue covers the yellow behind them.", .{});
}
