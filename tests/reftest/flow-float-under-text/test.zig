//! A float whose negative right margin lets the lines of the paragraph
//! after it start over its right half, from a sheet read at run time. The
//! float paints over the background of that paragraph and of the block
//! before it, and under the paragraph's text, as CSS 2.2 Appendix E paints
//! the backgrounds of the blocks in flow (step 4), then the floats (step
//! 5), then the content of the lines (step 7).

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
