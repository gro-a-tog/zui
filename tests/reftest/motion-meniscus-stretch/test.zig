//! Three knobs that a click sends across their tracks, each between two
//! spacers whose widths move on curves of their own, held 0.2, 0.5 and 0.7
//! of the way through: the knob stretches toward where it goes and its
//! back catches up.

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
    inline for (.{ "t0", "t1", "t2" }) |name| {
        const track = ui.open(.{ .classes = classes(&.{ "track", name }) });
        defer ui.close(track);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"knob"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
}
