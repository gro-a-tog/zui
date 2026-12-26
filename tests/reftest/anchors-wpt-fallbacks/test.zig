//! Menus that do not fit where they are asked for and take the first other place
//! that holds them, from a sheet read at run time.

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
    leaf(ui, &.{ "button", "free" });
    leaf(ui, &.{ "button", "right" });
    leaf(ui, &.{ "button", "low" });
    leaf(ui, &.{ "button", "corner" });
    leaf(ui, &.{ "button", "middle" });
    leaf(ui, &.{ "menu", "of-free" });
    leaf(ui, &.{ "menu", "of-right" });
    leaf(ui, &.{ "menu", "of-low" });
    leaf(ui, &.{ "menu", "of-corner" });
    leaf(ui, &.{ "menu", "of-middle" });
    leaf(ui, &.{ "menu", "tallest" });
}
