//! The CSS-wide keywords in a sheet read at run time: `initial` gives a
//! property the value its specification starts it at, which for
//! `flex-direction` and `align-items` is not zui's default, `inherit` takes
//! the parent's, `unset` takes either, `revert` rolls back to zui's
//! defaults, and `revert-layer` to the layers before, from a normal and
//! from an important declaration.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn panel(ui: *zui.Ui, comptime kind: []const u8, comptime bits: []const []const []const u8) void {
    const node = ui.open(.{ .classes = classes(&.{ "panel", kind }) });
    defer ui.close(node);
    inline for (bits) |names| ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    panel(ui, "initial", &.{ &.{"bit"}, &.{"bit"} });
    panel(ui, "inherit", &.{ &.{"bit"}, &.{"bit"} });
    panel(ui, "reset", &.{ &.{ "bit", "unset" }, &.{ "bit", "revert" }, &.{ "bit", "layered", "back" } });
}
