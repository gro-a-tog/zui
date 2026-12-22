//! Bars whose transitions are written inside an `@media` rule nested in
//! their rules, held 250 milliseconds after a click, with conditions that
//! hold and one that does not.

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
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b0" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b1" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "bar", "b3" }) }));
}
