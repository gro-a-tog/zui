//! Three boxes that a click sends toward one transform and a second click
//! toward a third while they move, held after the second click: each
//! starts again from where it shows, with its whole time and from rest.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// How many times the page was clicked, as its `onclick` moves its class
/// from none to `one` and from `one` to `two`.
var clicks: u8 = 0;

pub fn declare(ui: *zui.Ui) void {
    const names: []const zui.Tape.Class = switch (clicks) {
        0 => classes(&.{"page"}),
        1 => classes(&.{ "page", "one" }),
        else => classes(&.{ "page", "two" }),
    };
    const page = ui.open(.{ .classes = names, .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) clicks +|= 1;
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b0" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b1" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "b2" }) }));
}
