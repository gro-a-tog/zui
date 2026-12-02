//! Background layers from a sheet read at run time: a tiled gradient over a
//! gradient over a color, the shorthand with a place, a size and a tiling,
//! a radial and a conic gradient, a layer cut to the content box, and
//! repeating stripes, whose edges no pixel's center lies on.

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
    inline for (.{ "tiled", "strip", "glow", "wheel", "boxed", "stripes" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
