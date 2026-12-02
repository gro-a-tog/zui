//! Collapsed borders from a sheet read at run time, and how CSS 2.2
//! section 17.6.2.1 chooses between the borders that meet at an edge: the
//! table's wide border wins at its edges, a column's border over the
//! cells' thinner ones, a cell's wide border over its neighbours', and of
//! two borders of one width a solid one over a dashed one.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn row(ui: *zui.Ui, comptime cells: []const []const []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(element);
    inline for (cells) |names| {
        const cell = ui.open(.{ .classes = classes(names) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    ui.close(ui.open(.{ .classes = classes(&.{"col"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "col", "marked" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{"col"}) }));
    const plain: []const []const u8 = &.{"cell"};
    row(ui, &.{ plain, plain, plain });
    row(ui, &.{ plain, &.{ "cell", "hot" }, plain });
    row(ui, &.{ plain, plain, plain });
    row(ui, &.{ &.{ "cell", "dash" }, &.{ "cell", "solid" }, plain });
}
