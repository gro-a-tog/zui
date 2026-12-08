//! Gradients from a sheet read at run time that mix their colors in a color
//! space of css-color-4 §12: Oklch the shorter and the longer way round,
//! Oklab, Lab, HSL with an increasing hue and linear sRGB, a radial and a
//! conic gradient in Oklch, and a stop past sRGB's legacy syntax, which
//! mixes the gradient in Oklab by default.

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
    inline for (.{ "oklch", "longer", "oklab", "lab", "hsl", "linear", "radial", "conic", "modern" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
