//! Names of the lines of a subgrid in `repeat()`, and of a grid that is no
//! subgrid (css-grid-2 §subgrid-listing).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element with no child.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

/// A box of the classes `names` around one element for each of `items`.
fn row(ui: *zui.Ui, comptime names: []const []const u8, comptime items: []const []const u8) void {
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    inline for (items) |item| leaf(ui, &.{item});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const grid = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid);
        row(ui, &.{ "sub", "filled" }, &.{ "b", "c", "end" });
        row(ui, &.{ "sub", "twice" }, &.{ "second", "to" });
        row(ui, &.{ "sub", "full" }, &.{ "b", "last" });
    }
    row(ui, &.{"alone"}, &.{ "first", "named" });
}
