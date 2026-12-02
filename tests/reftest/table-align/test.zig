//! `vertical-align` on cells from a sheet read at run time (CSS 2.2 section
//! 17.5.3): beside a tall cell, content at the top, the middle and the
//! bottom of its row, and two cells on the row's baseline, one of which has
//! more padding above its box, so that the other moves down to its
//! baseline. A cell with no content keeps no baseline.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn cell(ui: *zui.Ui, comptime names: []const []const u8, comptime box: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    if (box.len != 0) ui.close(ui.open(.{ .classes = classes(box) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    cell(ui, &.{ "cell", "top" }, &.{ "box", "tall" });
    cell(ui, &.{ "cell", "top" }, &.{"box"});
    cell(ui, &.{ "cell", "middle" }, &.{"box"});
    cell(ui, &.{ "cell", "bottom" }, &.{"box"});
    cell(ui, &.{"cell"}, &.{"box"});
    cell(ui, &.{ "cell", "low" }, &.{"box"});
    cell(ui, &.{"cell"}, &.{});
}
