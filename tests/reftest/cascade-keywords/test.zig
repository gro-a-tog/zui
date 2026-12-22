//! The CSS-wide keywords in a sheet read at run time: `initial`, `inherit`,
//! `unset`, `revert` to zui's defaults, and `revert-layer`. The initial
//! `flex-direction` and `align-items` differ from zui's defaults.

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
