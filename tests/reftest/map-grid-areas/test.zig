//! A grid set by a sheet alone: named areas from `grid-template`, items
//! placed by `grid-area` and `grid-column`, gutters, an item placed inside
//! its area, and a second grid that places its items itself.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element of the classes `names`, with nothing inside.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    {
        const areas = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(areas);
        leaf(ui, &.{"main"});
        leaf(ui, &.{"head"});
        leaf(ui, &.{"foot"});
        leaf(ui, &.{"nav"});
        leaf(ui, &.{"side"});
    }
    const auto = ui.open(.{ .classes = classes(&.{"auto"}) });
    defer ui.close(auto);
    leaf(ui, &.{"cell"});
    leaf(ui, &.{"wide"});
    leaf(ui, &.{"cell"});
    leaf(ui, &.{"cell"});
}
