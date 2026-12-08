//! A link whose sheet gives it a transition of its color and an underline
//! in currentcolor, turned from red to blue by a click on the page and
//! held half way.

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

pub const known_difference = "The cascade computes a sheet's currentcolor in text-decoration-color to the element's color when it restyles it, so the underline takes the blue at the end of the transition at once while the text moves through purple. .audit/probes/paint-faults/README.md says what a fix needs.";

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = if (is_on) classes(&.{ "page", "on" }) else classes(&.{"page"}), .clickable = true });
    defer ui.close(page);
    if (ui.wasClicked(page)) is_on = !is_on;
    const link = ui.open(.{ .classes = classes(&.{"link"}) });
    defer ui.close(link);
    ui.write("Half way blue", .{});
}
