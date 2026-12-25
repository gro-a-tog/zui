//! Rows, columns and their groups from a sheet read at run time paint
//! their backgrounds under the cells they hold and not in the spacing, as
//! WebKit paints them (CSS 2.2 section 17.5.1), with spanning, hidden and
//! missing cells.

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
            const row = ui.open(.{ .classes = classes(&.{ "row", "first", "odd" }) });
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
