//! Border images from a sheet read at run time, as css-backgrounds-3 draws
//! them: a gradient sliced at its border's width, a gradient that fills the
//! middle at half its slice, and a picture of nine squares stretched,
//! repeated, rounded and spaced along the sides, set wider than its border,
//! pushed outside the box, and given by the longhands. The body names no
//! picture.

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
    inline for (.{ "gradient", "fill", "stretch", "repeat", "round", "space", "wide", "outset", "longhands" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
