//! Fixed table layout from a sheet read at run time (CSS 2.2 section
//! 17.5.2.1): the first row's widths size the columns, the columns with
//! none share what is left equally, a width in a later row changes
//! nothing, and column elements that ask for less than the table has grow
//! in proportion.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn textCell(ui: *zui.Ui, comptime names: []const []const u8, text: []const u8) void {
    const cell = ui.open(.{ .classes = classes(names) });
    defer ui.close(cell);
    ui.write(text, .{ .wrap = .words });
}

fn boxCell(ui: *zui.Ui, comptime names: []const []const u8, comptime width: []const u8) void {
    const cell = ui.open(.{ .classes = classes(names) });
    defer ui.close(cell);
    ui.close(ui.open(.{ .classes = classes(&.{ "box", width }) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const table = ui.open(.{ .classes = classes(&.{"table"}) });
        defer ui.close(table);
        {
            const row = ui.open(.{ .classes = classes(&.{"row"}) });
            defer ui.close(row);
            textCell(ui, &.{ "cell", "first" }, "Fixed");
            boxCell(ui, &.{"cell"}, "w30");
            boxCell(ui, &.{"cell"}, "w50");
        }
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        textCell(ui, &.{"cell"}, "Two");
        boxCell(ui, &.{ "cell", "later" }, "w90");
        boxCell(ui, &.{"cell"}, "w30");
    }
    const table = ui.open(.{ .classes = classes(&.{"table"}) });
    defer ui.close(table);
    ui.close(ui.open(.{ .classes = classes(&.{ "col", "narrow" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "col", "wide" }) }));
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    textCell(ui, &.{"cell"}, "Columns");
    boxCell(ui, &.{"cell"}, "w50");
}
