//! 3D transforms with no perspective, set by a sheet alone: turns about
//! each axis and about a vector, a skew and a scale, a `matrix3d()`, and a
//! turn about a corner that `transform-origin` names.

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
    inline for (.{ "y", "x", "skew", "matrix", "axis", "origin" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}
