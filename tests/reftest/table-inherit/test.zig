//! `caption-side` and `empty-cells` from a sheet read at run time, which
//! CSS inherits (CSS 2.2 sections 17.4.1 and 17.6.1.1). An element around
//! the first and the third table sets both, which their captions and empty
//! cells take, and a row of the third sets `empty-cells` back to `show` for
//! its cells. The second table sets both on itself, and its caption and
//! one of its empty cells set the initial values over them.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A cell of the classes `names`, with a box inside when `is_full`.
fn cell(ui: *zui.Ui, comptime names: []const []const u8, is_full: bool) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    if (is_full) ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
}

/// A table of the classes `names` with a caption of the classes `caption`,
/// a row of `columns` full cells, and a row of the classes `last` whose
/// first cell is full and whose others are empty, the second of the
/// classes `second`.
fn table(ui: *zui.Ui, comptime names: []const []const u8, comptime caption: []const []const u8, comptime last: []const []const u8, comptime second: []const []const u8, columns: usize) void {
    const element = ui.open(.{ .classes = classes(names) });
    defer ui.close(element);
    {
        const label = ui.open(.{ .classes = classes(caption) });
        defer ui.close(label);
        ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
    }
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (0..columns) |c| {
            const element_id: zui.Tape.Id = .index(c);
            const full = ui.open(.{ .id = element_id, .classes = classes(&.{"cell"}) });
            defer ui.close(full);
            ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
        }
    }
    const row = ui.open(.{ .classes = classes(last) });
    defer ui.close(row);
    cell(ui, &.{"cell"}, true);
    cell(ui, second, false);
    if (columns > 2) cell(ui, &.{"cell"}, false);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const around = ui.open(.{ .classes = classes(&.{"around"}) });
        defer ui.close(around);
        table(ui, &.{"table"}, &.{"caption"}, &.{"row"}, &.{"cell"}, 2);
        table(ui, &.{"table"}, &.{"caption"}, &.{ "row", "show" }, &.{"cell"}, 2);
    }
    table(ui, &.{ "table", "self" }, &.{ "caption", "top" }, &.{"row"}, &.{ "cell", "show" }, 3);
}
