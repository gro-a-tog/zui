//! Radii that are percentages, or one length across and another down
//! (css-borders-4 §3.1), on a background, a border, a shadow, an outline and
//! what an element clips.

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
    inline for (.{ "ellipse", "slash", "border", "corners", "shadow", "blur", "clip", "outline", "pill" }) |name| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", name }) });
        defer ui.close(tile);
        ui.close(ui.open(.{ .classes = classes(&.{"inside"}) }));
    }
}
