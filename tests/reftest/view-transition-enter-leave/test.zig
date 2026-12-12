//! A click hides one named box and shows another inside a view transition,
//! held 500 milliseconds into the second it takes: the box that is gone
//! fades out where it was, and the box that came fades in over it.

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
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "gone" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "came" }) }));
}
