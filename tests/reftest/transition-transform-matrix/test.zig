//! Three boxes that a click gives a list of transform functions that does
//! not pair with their own, and a second click gives back their own while
//! they move, held after the second click: each goes back by matrices from
//! the matrix it shows, in the part of its time it had run.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Whether the clicks left the page on, as its `onclick` toggles its class.
var is_on = false;

fn box(ui: *zui.Ui, comptime name: []const u8) void {
    const moved = ui.open(.{ .classes = classes(&.{ "box", name }) });
    defer ui.close(moved);
    ui.close(ui.open(.{ .classes = classes(&.{"stripe"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    box(ui, "b0");
    box(ui, "b1");
    box(ui, "b2");
}
