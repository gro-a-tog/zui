//! Six bars that a click grows with the timing function spring(1 199.25 11
//! 5.5), held 100 milliseconds in, each further in by a negative delay, so
//! that the page samples the spring before, at and after its first swing
//! past the end.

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
    inline for (.{ "b0", "b1", "b2", "b3", "b4", "b5" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
}
