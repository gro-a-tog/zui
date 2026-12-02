//! Four boxes that a click gives a transform, which the sheet's transition
//! of `transform` moves them to in a second, held 250 milliseconds in: two
//! translations, one of them 500 milliseconds in by a negative delay, a
//! rotation and a scale eased out. Each box moves as a plane, and no box
//! has a transform before the click.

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
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b0" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b1" }) }));
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b2" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b3" }) }));
}
