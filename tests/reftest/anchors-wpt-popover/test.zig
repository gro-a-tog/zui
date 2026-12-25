//! Popovers in the top layer that a sheet read at run time places beside the
//! buttons that opened them, out of the clip around those.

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

fn popover(ui: *zui.Ui, comptime names: []const []const u8, to: zui.Ui.Node) void {
    ui.close(ui.open(.{ .classes = classes(names), .position = .{ .anchored = .{ .to = to } } }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = open(ui, &.{"page"});
    defer ui.close(page);
    const clip = open(ui, &.{"clip"});
    const near = open(ui, &.{ "button", "near" });
    ui.close(near);
    const far = open(ui, &.{ "button", "far" });
    ui.close(far);
    ui.close(clip);
    popover(ui, &.{ "popover", "menu" }, near);
    popover(ui, &.{ "popover", "turned" }, far);
    popover(ui, &.{ "popover", "tip" }, near);
}
