//! An inset whose sides turn to and from auto, which jump while its top
//! moves, and a margin, an inset and a maximum width that move between a
//! length and a percentage, held half way.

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

/// The class of each lane's box, in a list a runtime loop reads, so that
/// the lanes do not unroll into the body's evaluation at compile time.
const boxes = [_][]const zui.Tape.Class{ classes(&.{"i"}), classes(&.{"m"}), classes(&.{"r"}) };

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    for (boxes) |names| {
        const lane = ui.open(.{ .classes = classes(&.{"lane"}) });
        defer ui.close(lane);
        ui.close(ui.open(.{ .classes = names }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"x"}) }));
}
