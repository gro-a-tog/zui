//! Boxes that `translate`, `rotate` and `scale` move, held still in the
//! order css-transforms-2 applies them before `transform`, about the
//! content box, and moved by a click, held half way.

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

fn box(ui: *zui.Ui, comptime name: []const u8) void {
    const moved = ui.open(.{ .classes = classes(&.{ "box", name }) });
    defer ui.close(moved);
    ui.close(ui.open(.{ .classes = classes(&.{"stripe"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    inline for (.{ .{ "s0", "s1", "s2" }, .{ "t0", "t1", "t2" } }) |names| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (names) |name| box(ui, name);
    }
}
