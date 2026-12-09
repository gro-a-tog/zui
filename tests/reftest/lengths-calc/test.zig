//! A `calc()` of a length and a percentage in every property that takes
//! one, from a sheet read at run time: a margin, a minimum and a maximum
//! width, two flex bases, the insets of two boxes out of flow, and a grid
//! item's width, margin and height, each resolved against its own basis
//! as css-values-4 §10.9 keeps both parts.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}

fn pair(ui: *zui.Ui, comptime name: []const u8, comptime first: []const u8, comptime second: []const u8) void {
    const parent = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(parent);
    leaf(ui, first);
    leaf(ui, second);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    leaf(ui, "margin");
    leaf(ui, "min");
    leaf(ui, "max");
    pair(ui, "row", "basis", "rest");
    pair(ui, "pos", "abs", "end");
    pair(ui, "grid", "item", "tall");
}
