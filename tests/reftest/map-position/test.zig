//! Positioning set by a sheet alone: relative and absolute boxes, the
//! logical shorthands, a percentage, and `z-index`.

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
