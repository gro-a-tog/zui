//! Positioning set by a sheet alone: a relative box moved by its insets,
//! absolute boxes placed by theirs inside a relative containing block, the
//! logical shorthands and a percentage among them, and `z-index` stacking
//! them over the boxes in flow and over each other.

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
    inline for (.{ "flow", "over", "corner", "bottom", "band", "under", "moved" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}
