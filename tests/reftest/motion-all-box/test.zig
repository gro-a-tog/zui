//! A margin, the insets of a box placed absolutely, a maximum width and a
//! minimum height that a click moves, held half way.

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
    inline for (.{ .{ &.{"lane"}, "m" }, .{ &.{ "lane", "holder" }, "i" } }) |pair| {
        const lane = ui.open(.{ .classes = classes(pair[0]) });
        defer ui.close(lane);
        ui.close(ui.open(.{ .classes = classes(&.{pair[1]}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"x"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{"y"}) }));
}
