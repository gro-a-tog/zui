//! Four boxes with a stripe along their top that a click turns, held 500
//! milliseconds in: a full turn half way, a full turn three quarters of
//! the way by a negative delay, two turns at a quarter past one, and a
//! translation with a turn. Each pair of lists names the same functions,
//! so the transition moves them one by one and the turns show.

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

fn box(ui: *zui.Ui, comptime name: []const u8) void {
    const turned = ui.open(.{ .classes = classes(&.{ "box", name }) });
    defer ui.close(turned);
    ui.close(ui.open(.{ .classes = classes(&.{"stripe"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        box(ui, "b0");
        box(ui, "b1");
        box(ui, "b2");
    }
    box(ui, "b3");
}
