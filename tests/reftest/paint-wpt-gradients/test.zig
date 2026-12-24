//! Gradients that css-images-4 and css-color-4 add: one stop, a hue the long
//! way round, stops of display-p3 and an angle that is a calculation.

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
    inline for (.{ "single", "longer", "oklch", "wide", "lab", "conic", "far", "radial", "alpha" }) |name| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", name }) });
        defer ui.close(tile);
        ui.close(ui.open(.{ .classes = classes(&.{"inside"}) }));
    }
}
