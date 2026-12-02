//! Parts of a table in flex containers, from a sheet read at run time,
//! which css-display-3 section 2.7 makes blocks: a row that stacks its
//! boxes whatever its flex direction says, a group of rows whose cells get
//! the row and the table CSS makes inside it, a cell, a caption and a
//! column that each lay out and paint as a block. A block holding only
//! cells holds a table CSS makes around them, and a flex container holding
//! the same cells lays them out as blocks, one under the other.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn box(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

/// An element of the classes `names` that holds a box of the classes
/// `inner`.
fn around(ui: *zui.Ui, comptime names: []const []const u8, comptime inner: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    box(ui, inner);
}

/// Two cells, one with a box and one with a wide box.
fn cells(ui: *zui.Ui) void {
    around(ui, &.{"cell"}, &.{"box"});
    around(ui, &.{"cell"}, &.{ "box", "wide" });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const flex = ui.open(.{ .classes = classes(&.{"flex"}) });
        defer ui.close(flex);
        {
            const row = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(row);
            box(ui, &.{"box"});
            box(ui, &.{ "box", "wide" });
        }
        {
            const group = ui.open(.{ .classes = classes(&.{"group"}) });
            defer ui.close(group);
            cells(ui);
        }
        around(ui, &.{"cell"}, &.{"box"});
        around(ui, &.{"caption"}, &.{ "box", "wide" });
        box(ui, &.{"col"});
    }
    const flex = ui.open(.{ .classes = classes(&.{"flex"}) });
    defer ui.close(flex);
    {
        const stack = ui.open(.{ .classes = classes(&.{"stack"}) });
        defer ui.close(stack);
        cells(ui);
    }
    const block = ui.open(.{ .classes = classes(&.{"block"}) });
    defer ui.close(block);
    cells(ui);
}
