//! A radial gradient under the transform of its box: a turn, a skew, a
//! turn about the vertical axis, and a circle off center in a turned box.
//! The center, the radii and the shape follow the transform, as
//! css-transforms-1 paints a box into its transformed plane.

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
    const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
    defer ui.close(stage);
    inline for (.{ "turn", "skew", "flip" }) |name| ui.close(ui.open(.{ .classes = classes(&.{ "glint", name }) }));
    ui.close(ui.open(.{ .classes = classes(&.{"spot"}) }));
}
