//! Three selections that a click moves from the first row of a list to
//! the third, each between two spacers whose heights move on curves of
//! their own, held a quarter, half and three quarters of the way: the
//! selection stretches down and its top follows.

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
    inline for (.{ "l0", "l1", "l2" }) |name| {
        const list = ui.open(.{ .classes = classes(&.{ "list", name }) });
        defer ui.close(list);
        ui.close(ui.open(.{ .classes = classes(&.{"a"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"selection"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"b"}) }));
    }
}
