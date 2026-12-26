//! Boxes that hide with an anchor that a clip hides, or where they do not fit,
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
        const list = open(ui, &.{"list"});
        defer ui.close(list);
        leaf(ui, &.{ "row", "shown" });
        leaf(ui, &.{ "row", "partly" });
        leaf(ui, &.{ "row", "cut" });
    }
    leaf(ui, &.{ "tip", "of-shown" });
    leaf(ui, &.{ "tip", "of-partly" });
    leaf(ui, &.{ "tip", "of-cut" });
    leaf(ui, &.{ "tip", "of-tip" });
    leaf(ui, &.{ "tip", "of-hidden" });
    leaf(ui, &.{ "tip", "always" });
    leaf(ui, &.{ "tip", "wide" });
    leaf(ui, &.{ "tip", "fits" });
}
