//! Boxes against an anchor that columns break, in the columns and outside them,
//! from a sheet read at run time.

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
    {
        const columns = open(ui, &.{"columns"});
        defer ui.close(columns);
        {
            const held = open(ui, &.{"held"});
            defer ui.close(held);
            leaf(ui, &.{"lead"});
            leaf(ui, &.{"anchor"});
            leaf(ui, &.{"inside"});
        }
    }
    leaf(ui, &.{"under"});
    leaf(ui, &.{"frame"});
}
