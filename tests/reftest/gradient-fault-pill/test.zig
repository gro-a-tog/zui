//! Pill buttons with linear gradient layers over a color, each clipped to
//! the curve of the border box's corners (css-backgrounds-3
//! §corner-clipping).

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
    inline for (.{ "pill", "thick" }) |name| ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}
