//! Tables that clip, scroll nowhere and contain their paint, from a sheet
//! read at run time.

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

/// A table of the class `kind` with one cell, which holds a box of the class
/// `content`, and a caption that holds one of the class `caption`.
fn table(ui: *zui.Ui, comptime kind: []const u8, comptime caption: ?[]const u8, comptime content: []const u8) void {
    const grid = open(ui, &.{ "table", kind });
    defer ui.close(grid);
    if (caption) |width| {
        const above = open(ui, &.{"caption"});
        defer ui.close(above);
        leaf(ui, &.{ "box", width });
    }
    const row = open(ui, &.{"row"});
    defer ui.close(row);
    const cell = open(ui, &.{"cell"});
    defer ui.close(cell);
    leaf(ui, &.{ "box", content });
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    table(ui, "auto", null, "w90");
    table(ui, "scroll", "w40", "w90");
    table(ui, "round", null, "w90");
    table(ui, "contained", "w90", "w40");
}
