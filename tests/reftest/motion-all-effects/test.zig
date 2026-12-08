//! Filters and clip paths that a click moves, held half way.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Whether a click turned the page on, as its `onclick` toggles its class.
var is_on = false;

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    for ([_][]const []const zui.Tape.Class{ &.{ classes(&.{ "box", "f0" }), classes(&.{ "box", "f1" }), classes(&.{ "box", "f2" }) }, &.{ classes(&.{ "box", "c0" }), classes(&.{ "box", "c1" }) } }) |boxes| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        for (boxes) |names| ui.close(ui.open(.{ .classes = names }));
    }
}
