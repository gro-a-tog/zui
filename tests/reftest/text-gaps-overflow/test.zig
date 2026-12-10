//! `text-overflow: ellipsis` acts only on the rows of the block that sets
//! it, and only where that block clips its overflow (css-overflow-3 §3.2):
//! the first block's row ends in an ellipsis, the second's, whose overflow
//! is visible, runs on, and the row of the block inside the third is cut
//! by its clip with no ellipsis, since CSS does not inherit the property.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn line(ui: *zui.Ui, comptime class: []const zui.Tape.Class, words: []const u8) void {
    const box = ui.open(.{ .classes = class });
    defer ui.close(box);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    line(ui, classes(&.{ "line", "clipped", "ellipsis" }), "A row far too long for its block runs past it.");
    line(ui, classes(&.{ "line", "ellipsis" }), "A visible row far too long for its block.");
    const outer = ui.open(.{ .classes = classes(&.{ "line", "clipped", "ellipsis" }) });
    defer ui.close(outer);
    line(ui, classes(&.{"inner"}), "An inner block row far too long for it.");
}
