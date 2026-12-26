//! Boxes that take a side or a size from an anchor by name, one between two of
//! them, and one beside the element that it is a part of, from a sheet read at
//! run time.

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

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    leaf(ui, &.{"tag"});
    leaf(ui, &.{"from"});
    leaf(ui, &.{"to"});
    leaf(ui, &.{"line"});
    leaf(ui, &.{"under"});
    leaf(ui, &.{"share"});
    leaf(ui, &.{"missing"});
    leaf(ui, &.{"square"});
}
