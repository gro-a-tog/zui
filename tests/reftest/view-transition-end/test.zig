//! A click changes the page inside a view transition with the timing the
//! user agent gives it, held a second after the click: the transition is
//! over, and the page shows its new state.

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
}
