//! The lines of a vertical text run beside it: line-over is on the right and
//! line-under on the left, and the reverse in `sideways-lr`, where the letters lie
//! on their other side (css-writing-modes-4 §6.3, css-text-decor-4 §2.6). A shadow
//! falls by the axes of the screen.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A paragraph of the classes `names`, which holds `words`.
fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    paragraph(ui, &.{ "line", "under" }, "underlined");
    paragraph(ui, &.{ "line", "left" }, "under left");
    paragraph(ui, &.{ "line", "right" }, "under right");
    paragraph(ui, &.{ "line", "over" }, "overlined");
    paragraph(ui, &.{ "line", "through" }, "through");
    paragraph(ui, &.{ "line", "shadow" }, "shadowed");
    paragraph(ui, &.{ "line", "right", "over" }, "over moved");
    paragraph(ui, &.{ "line", "lr", "right" }, "under right");
    paragraph(ui, &.{ "line", "rl", "under" }, "underlined");
    paragraph(ui, &.{ "line", "rl", "over" }, "overlined");
    paragraph(ui, &.{ "line", "rl", "through" }, "through");
    paragraph(ui, &.{ "line", "up", "under" }, "underlined");
    paragraph(ui, &.{ "line", "up", "over" }, "overlined");
    paragraph(ui, &.{ "line", "up", "through" }, "through");
}
