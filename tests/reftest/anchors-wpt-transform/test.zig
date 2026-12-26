//! Boxes against anchors that a transform moves, turns or scales, from a sheet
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

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    {
        const moved = open(ui, &.{"moved"});
        defer ui.close(moved);
        leaf(ui, &.{"first"});
    }
    leaf(ui, &.{"turned"});
    leaf(ui, &.{"scaled"});
    leaf(ui, &.{ "box", "of-moved" });
    leaf(ui, &.{ "box", "of-turned" });
    leaf(ui, &.{ "box", "as-turned" });
    leaf(ui, &.{ "box", "of-scaled" });
}
