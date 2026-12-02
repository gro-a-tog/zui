//! Groups of rows and of columns from a sheet read at run time (CSS 2.2
//! sections 17.2 and 17.5.1): the footer is declared first and goes last,
//! the header is declared after the body and goes first, and a column
//! group, a column, the groups and a row paint their backgrounds under the
//! cells. The table has no spacing, since WebKit paints a row's background
//! under each of its cells and zui across the row's whole width.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn row(ui: *zui.Ui, comptime names: []const []const u8) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    for (0..3) |index| {
        const cell = ui.open(.{ .id = .index(index), .classes = classes(&.{"cell"}) });
        defer ui.close(cell);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
    }
}

fn group(ui: *zui.Ui, comptime name: []const u8, comptime rows: []const []const []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(element);
    inline for (rows) |names| row(ui, names);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    {
        const columns = ui.open(.{ .classes = classes(&.{"cols"}) });
        defer ui.close(columns);
        ui.close(ui.open(.{ .classes = classes(&.{"col"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "col", "mid" }) }));
    }
    group(ui, "foot", &.{&.{"row"}});
    group(ui, "body", &.{ &.{ "row", "odd" }, &.{"row"} });
    group(ui, "head", &.{&.{"row"}});
}
