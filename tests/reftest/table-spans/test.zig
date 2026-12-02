//! Cells that span columns and rows, from HTML's colspan and rowspan and
//! zui's `column_span` and `row_span`, in a table a sheet read at run time
//! styles: a wide cell widens the columns it spans by their largest widths,
//! and a tall one adds what its rows lack to its last row (CSS 2.2 sections
//! 17.5.2.2 and 17.5.3). The page's rows have no group, which HTML gives
//! them and CSS makes, and both lay out the same.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn cell(ui: *zui.Ui, columns: u16, rows: u16, comptime box: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{"cell"}), .column_span = columns, .row_span = rows });
    defer ui.close(element);
    ui.close(ui.open(.{ .classes = classes(box) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, 1, 2, &.{ "box", "tall", "w30" });
        cell(ui, 2, 1, &.{ "box", "w120" });
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, 1, 1, &.{ "box", "w20" });
        cell(ui, 1, 1, &.{ "box", "w40" });
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    cell(ui, 3, 1, &.{ "box", "w200" });
}
