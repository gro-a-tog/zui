//! Three popovers that a click opens from their buttons, drawn with the
//! buttons through a filter element of a blur and a color matrix that
//! steepens alpha, held 0.1, 0.25 and 0.7 of a second in: a blob joined to
//! its button by a neck, a larger one rising clear, and the popover at rest.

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

/// Whether the clicks left the page on, as its `onclick` toggles its class.
var is_on = false;

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    inline for (.{ "s0", "s1", "s2" }) |name| {
        const stage = ui.open(.{ .classes = classes(&.{ "stage", name }) });
        defer ui.close(stage);
        ui.close(ui.open(.{ .classes = classes(&.{"pop"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"button"}) }));
    }
}
