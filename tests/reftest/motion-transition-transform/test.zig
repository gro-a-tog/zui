//! Boxes that a transition of `transform` moves after a click, held 250
//! milliseconds in. Each box moves as a plane, and none has a transform
//! before the click.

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
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b0" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b1" }) }));
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b3" }) }));
}
