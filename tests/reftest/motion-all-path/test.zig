//! Boxes on a ray, a path and a circle that a click moves along, held half
//! way, as `offset-path` and `offset-distance` place them.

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
    inline for (.{ "ray", "climb", "round" }) |name| {
        const track = ui.open(.{ .classes = classes(&.{"track"}) });
        defer ui.close(track);
        ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    }
}
