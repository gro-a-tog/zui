//! `background-clip: border-area` from a sheet read at run time
//! (css-backgrounds-4 §2.8): a background shows only where the border
//! paints, whatever the border's color. A transparent solid border of one
//! width, a gradient under a border of four widths, a double border, whose
//! gap shows none of it, a border with one side of the style `none`, a
//! color with no image, and a layer in the ring over a layer in the
//! padding box.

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
    inline for (.{ "ring", "widths", "double", "open", "color", "layers" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
