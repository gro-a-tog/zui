//! The backgrounds of rows and columns under the round corners of each cell
//! (CSS 2.2 §17.5.1, css-backgrounds-3 §corner-clipping).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    table(ui, &.{"table"}, &.{}, &.{ "row", "blue" }, &.{ &.{"cell"}, &.{ "cell", "one" }, &.{ "cell", "framed" }, &.{ "cell", "square" } });
    table(ui, &.{"table"}, &.{ &.{ "column", "blue" }, &.{"column"}, &.{ "column", "shaded" } }, &.{"row"}, &.{ &.{"cell"}, &.{"cell"}, &.{ "cell", "one" } });
    table(ui, &.{"table"}, &.{}, &.{ "row", "shaded" }, &.{ &.{"cell"}, &.{ "cell", "one" }, &.{ "cell", "framed" } });
    table(ui, &.{ "table", "collapsed" }, &.{}, &.{ "row", "blue" }, &.{ &.{"cell"}, &.{ "cell", "one" } });
}

fn table(ui: *zui.Ui, comptime names: []const []const u8, comptime columns: []const []const []const u8, comptime row_names: []const []const u8, comptime cells: []const []const []const u8) void {
    const around = ui.open(.{ .classes = classes(names) });
    defer ui.close(around);
    if (columns.len != 0) {
        const group = ui.open(.{ .classes = classes(&.{"columns"}) });
        defer ui.close(group);
        inline for (columns) |column| ui.close(ui.open(.{ .classes = classes(column) }));
    }
    const row = ui.open(.{ .classes = classes(row_names) });
    defer ui.close(row);
    inline for (cells) |cell| ui.close(ui.open(.{ .classes = classes(cell) }));
}
