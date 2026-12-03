//! Three pairs of droplets that a click moves together, drawn through a
//! filter element of a blur and a color matrix that steepens alpha, held
//! 500 milliseconds in: a pair half way that stays two, a pair joined by a
//! neck, and a pair at rest that is one blob.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// The page's `<feColorMatrix>`, which keeps the color and takes alpha `a`
/// to `24a - 10`.
const steep: zui.style.paint.ColorMatrix = .{ .{ 1, 0, 0, 0, 0 }, .{ 0, 1, 0, 0, 0 }, .{ 0, 0, 1, 0, 0 }, .{ 0, 0, 0, 24, -10 } };

/// The page's `<filter id="goo">`.
pub const filters: []const zui.style.paint.FilterElement = &.{.{ .id = "goo", .primitives = &.{ .{ .blur = 6.5 }, .{ .color_matrix = &steep } } }};

/// Whether a click turned the page on, as the page's `onclick` toggles its
/// class.
var is_on = false;

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
    defer ui.close(stage);
    inline for (.{ "r0", "r1", "r2" }) |name| {
        const row = ui.open(.{ .classes = classes(&.{ "row", name }) });
        defer ui.close(row);
        ui.close(ui.open(.{ .classes = classes(&.{ "drop", "l" }) }));
        ui.close(ui.open(.{ .classes = classes(&.{ "drop", "r" }) }));
    }
}
