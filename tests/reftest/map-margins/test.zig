//! Margins in block flow, set by a sheet alone: siblings' vertical margins
//! collapse, auto margins center a block, a negative margin pulls one out,
//! the logical shorthands give the physical sides, and a percentage is of
//! the containing block's width.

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
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    leaf(ui, &.{"a"});
    leaf(ui, &.{"b"});
    leaf(ui, &.{"centered"});
    leaf(ui, &.{"pulled"});
    const wrap = ui.open(.{ .classes = classes(&.{"wrap"}) });
    defer ui.close(wrap);
    leaf(ui, &.{"inner"});
    leaf(ui, &.{"right"});
}
