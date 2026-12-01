//! 3D transforms under a perspective, set by a sheet alone: a turn about
//! the vertical axis, a tilt about the top edge moved toward the viewer,
//! and a flat list of functions.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// An element of the classes `names`, with nothing inside.
fn leaf(ui: *zui.Ui, comptime names: []const []const u8) void {
    ui.close(ui.open(.{ .classes = classes(names) }));
}

pub fn declare(ui: *zui.Ui) void {
    const stage = ui.open(.{ .classes = classes(&.{"stage"}) });
    defer ui.close(stage);
    inline for (.{ "card", "tilt", "flat" }) |name| leaf(ui, &.{name});
}

pub const known_difference = "WebKitGTK in the reference harness paints 3D transforms without compositing, so it drops the perspective and draws each plane as an affine flattening; zui draws the perspective CSS defines (.audit/probes/css-map/README.md).";
