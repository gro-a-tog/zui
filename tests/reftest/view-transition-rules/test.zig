//! A click changes the page inside a view transition whose pictures the
//! sheet's rules move, held 500 milliseconds in: a group that takes two
//! seconds, an old picture that does not show, a new one that shows whole,
//! and a picture that a rule with `:only-child` slides in.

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
    ui.close(ui.open(.{ .classes = classes(&.{"came"}) }));
}
