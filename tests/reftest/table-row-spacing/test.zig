//! Rows, a group of rows, columns and a group of columns from a sheet read
//! at run time, each painting its background under every cell it holds and
//! not in the spacing between the cells, as WebKit paints them (CSS 2.2
//! section 17.5.1): a cell that spans two rows takes its first row's
//! background, an empty cell that hides takes none, and a row with fewer
//! cells than the table has columns paints none where it has no cell.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn cell(ui: *zui.Ui, comptime names: []const []const u8, rows: u16, comptime box: ?[]const []const u8) void {
    const element = ui.open(.{ .classes = classes(names), .row_span = rows });
    defer ui.close(element);
    if (box) |inner| ui.close(ui.open(.{ .classes = classes(inner) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    {
        const group = ui.open(.{ .classes = classes(&.{"cols"}) });
        defer ui.close(group);
        ui.close(ui.open(.{ .classes = classes(&.{"col"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "col", "mid" }) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"col"}) }));
    const box: []const []const u8 = &.{"box"};
    {
        const body = ui.open(.{ .classes = classes(&.{"body"}) });
        defer ui.close(body);
        {
            const row = ui.open(.{ .classes = classes(&.{ "row", "odd" }) });
            defer ui.close(row);
            cell(ui, &.{"cell"}, 2, &.{ "box", "tall" });
            cell(ui, &.{"cell"}, 1, box);
            cell(ui, &.{ "cell", "own" }, 1, box);
        }
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        cell(ui, &.{"cell"}, 1, box);
        cell(ui, &.{"cell"}, 1, null);
    }
    {
        const row = ui.open(.{ .classes = classes(&.{ "row", "odd" }) });
        defer ui.close(row);
        cell(ui, &.{"cell"}, 1, box);
        cell(ui, &.{"cell"}, 1, box);
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    cell(ui, &.{"cell"}, 1, box);
}
