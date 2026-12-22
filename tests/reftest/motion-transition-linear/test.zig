//! Bars that a click grows along `linear()` easings, held 600 milliseconds
//! in, and a color and a paused keyframe animation along the first.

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
    for ([_][]const zui.Tape.Class{
        classes(&.{"bar"}),
        classes(&.{ "bar", "l1" }),
        classes(&.{ "bar", "l2" }),
        classes(&.{ "bar", "l3" }),
        classes(&.{ "bar", "l4" }),
        classes(&.{ "bar", "l5" }),
    }) |names| ui.close(ui.open(.{ .classes = names }));
}
