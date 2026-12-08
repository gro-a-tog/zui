//! Masks of more than one layer from a sheet read at run time, as
//! css-masking-1 composites them: a bar over a disc added, intersected,
//! subtracted and excluded, a mask of luminance, the mask shorthand with a
//! clip and an origin, and a layer placed by four values.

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
    inline for (.{ "add", "intersect", "subtract", "exclude", "luminance", "shorthand", "placed" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
