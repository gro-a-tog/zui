//! Boxes in the tracks that an anchor makes of the containing block, each
//! against the anchor, from a sheet read at run time.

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
    leaf(ui, &.{"button"});
    leaf(ui, &.{ "box", "top-left" });
    leaf(ui, &.{ "box", "top" });
    leaf(ui, &.{ "box", "top-right" });
    leaf(ui, &.{ "box", "left" });
    leaf(ui, &.{ "box", "over" });
    leaf(ui, &.{ "box", "right" });
    leaf(ui, &.{ "box", "menu" });
    leaf(ui, &.{ "box", "corner" });
    leaf(ui, &.{ "box", "high" });
    leaf(ui, &.{ "box", "strip" });
}
