//! A wrapping flex row set by a sheet alone: `order`, `align-self`,
//! `flex`, both gaps, and a second row that `flex-flow` turns around.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element of the classes `names`, with nothing inside.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        leaf(ui, &.{"item"});
        leaf(ui, &.{ "item", "last" });
        leaf(ui, &.{ "item", "end" });
        leaf(ui, &.{ "item", "first" });
        leaf(ui, &.{ "item", "mid" });
        leaf(ui, &.{ "item", "grow" });
        leaf(ui, &.{ "item", "stretch" });
        leaf(ui, &.{"item"});
    }
    const back = ui.open(.{ .classes = classes(&.{"back"}) });
    defer ui.close(back);
    leaf(ui, &.{"small"});
    leaf(ui, &.{ "small", "first" });
    leaf(ui, &.{"small"});
}
