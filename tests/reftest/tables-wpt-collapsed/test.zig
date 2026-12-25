//! Tables with a collapsed column and a collapsed row, whose cells hold more
//! than the room they are left, from a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn open(ui: *zui.Ui, comptime names: []const []const u8) zui.Ui.Node {
    return ui.open(.{ .classes = classes(names) });
}

fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(open(ui, names));
}

/// A row of the classes `names` with a cell for each of `boxes`, which holds a
/// box of its classes.
fn line(ui: *zui.Ui, comptime names: []const []const u8, comptime boxes: []const []const []const u8) void {
    const row = open(ui, names);
    defer ui.close(row);
    inline for (boxes) |box| {
        const cell = open(ui, &.{"cell"});
        defer ui.close(cell);
        leaf(ui, box);
    }
}

fn columns(ui: *zui.Ui) void {
    leaf(ui, &.{"column"});
    leaf(ui, &.{ "column", "gone" });
    leaf(ui, &.{"column"});
}

fn table(ui: *zui.Ui, comptime names: []const []const u8) void {
    const grid = open(ui, names);
    defer ui.close(grid);
    columns(ui);
    line(ui, &.{"row"}, &.{ &.{ "box", "w30" }, &.{ "box", "w90", "red" }, &.{ "box", "w20" } });
    line(ui, &.{ "row", "gone" }, &.{&.{ "box", "w20", "red", "seen" }});
    line(ui, &.{"row"}, &.{ &.{ "box", "w20" }, &.{ "box", "w90", "red" }, &.{ "box", "w20" } });
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    table(ui, &.{"table"});
    table(ui, &.{ "table", "joined" });
    {
        const grid = open(ui, &.{"table"});
        defer ui.close(grid);
        columns(ui);
        line(ui, &.{"row"}, &.{ &.{ "box", "w30" }, &.{ "box", "w90", "red" }, &.{ "box", "w20" } });
        const row = open(ui, &.{"row"});
        defer ui.close(row);
        const cell = ui.open(.{ .classes = classes(&.{"cell"}), .column_span = 3 });
        defer ui.close(cell);
        leaf(ui, &.{ "box", "w90" });
    }
}
