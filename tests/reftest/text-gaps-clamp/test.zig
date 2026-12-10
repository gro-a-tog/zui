//! `-webkit-line-clamp: 3` counts the rows of the blocks inside the
//! clamped block together, as css-overflow-4 §4.1 counts the lines of a
//! block formatting context and WebKitGTK clamps a vertical `-webkit-box`:
//! the first block shows its two rows, the second the one left, which ends
//! in an ellipsis, and the third none. In the second box a block of one
//! row leaves a paragraph after it two. zui reads the legacy property as
//! `line-clamp`, and its elements are columns, as a vertical
//! `-webkit-box` lays its blocks out. Each last row shown leaves room for
//! its ellipsis: where one does not, css-overflow-4 §4.2 takes whole words
//! off its end and WebKitGTK's legacy clamp takes letters.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn block(ui: *zui.Ui, words: []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{"block"}) });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    {
        const clamp = ui.open(.{ .classes = classes(&.{"clamp"}) });
        defer ui.close(clamp);
        block(ui, "First block of two rows, which the clamp counts.");
        block(ui, "Second block of two rows, cut after its first one.");
        block(ui, "Third.");
    }
    const clamp = ui.open(.{ .classes = classes(&.{"clamp"}) });
    defer ui.close(clamp);
    block(ui, "A block of one row.");
    const p = ui.openParagraph(.{ .classes = classes(&.{"paragraph"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write("A paragraph after it of three rows, of which two show, unmistakably ending in an ellipsis.", .{});
}
