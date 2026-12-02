//! Four bars with `display: none` that a click shows, held 250
//! milliseconds in: one that grows and turns blue from a top-level
//! `@starting-style`, one that grows from a `@starting-style` nested in
//! its rule, one whose `@starting-style` loses the cascade, and one with
//! none, which both show at once.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// Whether a click turned the page on, as the page's `onclick` toggles its
/// class.
var is_on = false;

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b0" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b1" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b3" }) }));
}
