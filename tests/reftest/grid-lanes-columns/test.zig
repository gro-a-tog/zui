//! Containers of lanes that stack their boxes down, from a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A container of the class `kind` with a box for each of `boxes`, which name
/// their classes.
fn lanes(ui: *zui.Ui, comptime kind: []const u8, comptime boxes: []const []const []const u8) void {
    const container = ui.open(.{ .classes = classes(&.{ "lanes", kind }) });
    defer ui.close(container);
    inline for (boxes) |names| ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    lanes(ui, "plain", &.{ &.{"a"}, &.{"b"}, &.{"c"}, &.{"a"}, &.{"b"}, &.{"a"} });
    lanes(ui, "across", &.{ &.{"a"}, &.{"b"}, &.{"c"}, &.{ "d", "wide" }, &.{"c"}, &.{"a"} });
    lanes(ui, "placed", &.{ &.{"d"}, &.{ "b", "second" }, &.{ "c", "last" }, &.{"a"}, &.{ "a", "wide" }, &.{ "c", "second" } });
    lanes(ui, "sized", &.{ &.{ "a", "broad" }, &.{"b"}, &.{ "c", "slim" }, &.{ "a", "slim" }, &.{"a"} });
    lanes(ui, "filled", &.{ &.{"a"}, &.{"b"}, &.{"c"}, &.{"b"}, &.{"a"}, &.{ "d", "wide" } });
    lanes(ui, "middle", &.{ &.{"a"}, &.{"b"}, &.{"c"}, &.{ "d", "wide" } });
}
