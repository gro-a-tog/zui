//! A droplet and a knob under reduced motion, held half way through the
//! 120 millisecond crossfade that replaces their squash and their stretch.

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
    ui.close(ui.open(.{ .classes = classes(&.{"drop"}) }));
    const track = ui.open(.{ .classes = classes(&.{"track"}) });
    defer ui.close(track);
    ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"knob"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"ghost"}) }));
}
