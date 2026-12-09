//! Conic gradients in border images, each slice of which css-backgrounds-3
//! stretches into its region by more one way than the other: a wheel of
//! colors sliced at 30 and drawn 16 wide, its middle filled; soft stripes of a
//! repeating conic gradient; and a wheel whose center lies off the middle.
//! A slice turns each angle of the gradient with it, as WebKit's picture
//! of the gradient does when it is stretched. The body names no image.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ "wheel", "stripes", "offset", "tall" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
