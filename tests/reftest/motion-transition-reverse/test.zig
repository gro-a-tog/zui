//! Four transitions that a click starts and a second click 500
//! milliseconds later sends back, held 250 milliseconds after it: linear,
//! eased in, delayed, and of a width, each reversed in the part of its
//! duration it had come, as css-transitions-1 §3.1 says.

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
    ui.close(ui.open(.{ .classes = classes(&.{"tile"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "t1" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "t2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "t3" }) }));
}
