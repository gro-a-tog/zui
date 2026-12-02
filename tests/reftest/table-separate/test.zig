//! The separated border model from a sheet read at run time (CSS 2.2
//! section 17.6.1): each cell keeps its own border, border-spacing apart
//! across and down, inside the table's padding and border, and in the
//! second table an empty cell paints nothing, as `empty-cells: hide` asks.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A row of cells, each holding a box of the width its name gives, or
/// nothing for an empty name.
fn row(ui: *zui.Ui, comptime widths: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(element);
    inline for (widths) |width| {
        const cell = ui.open(.{ .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        if (width.len != 0) ui.close(ui.open(.{ .classes = classes(&.{ "box", width }) }));
    }
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const table = ui.open(.{ .classes = classes(&.{"table"}) });
        defer ui.close(table);
        row(ui, &.{ "w20", "w50", "w30" });
        row(ui, &.{ "w30", "w20", "" });
    }
    const table = ui.open(.{ .classes = classes(&.{ "table", "hide" }) });
    defer ui.close(table);
    row(ui, &.{ "w20", "w50", "w30" });
    row(ui, &.{ "w30", "", "w20" });
}
