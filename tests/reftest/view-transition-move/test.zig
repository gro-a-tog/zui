//! A click changes the page inside a view transition, held 500 milliseconds
//! into the second it takes: a named card half way from its old box to its
//! new one, with its old and its new picture each at half their opacity
//! and added to each other, and a bar with no name in the root's pictures.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Whether the click turned the page on.
var is_on = false;

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) {
        is_on = !is_on;
        ui.startViewTransition();
    }
    ui.close(ui.open(.{ .classes = classes(&.{"card"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
}
