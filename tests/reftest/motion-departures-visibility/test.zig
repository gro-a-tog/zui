//! Squares whose visibility a click moves, held half way, beside one whose
//! keyframes of visibility are paused three quarters of the way.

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

/// The class of each square, in a list a runtime loop reads, so that the
/// squares do not unroll into the body's evaluation at compile time.
const squares = [_][]const zui.Tape.Class{ classes(&.{"v"}), classes(&.{"h"}), classes(&.{"c"}), classes(&.{"k"}) };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    for (squares) |names| ui.close(ui.open(.{ .classes = names }));
}
