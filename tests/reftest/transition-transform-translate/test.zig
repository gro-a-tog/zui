//! Four boxes that a click sends right and a second click sends back while
//! they move, held after the second click: each goes back from where it
//! shows in the part of its time it had run, as a width does.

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

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b0" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b1" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b3" }) }));
}
