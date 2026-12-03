//! Four tiles whose registered custom properties, a `<length>` and a
//! `<color>`, a click on the page moves by their computed values in a
//! second, held 100, 350, 600 and 850 milliseconds in: the widths and the
//! colors that the sheet reads from them with `var()`, three of them
//! started part of the way in by a negative delay.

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
    for ([_][]const zui.Tape.Class{ classes(&.{"tile"}), classes(&.{ "tile", "t1" }), classes(&.{ "tile", "t2" }), classes(&.{ "tile", "t3" }) }) |names| {
        ui.close(ui.open(.{ .classes = names }));
    }
}
