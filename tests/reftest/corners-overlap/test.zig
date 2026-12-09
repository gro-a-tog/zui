//! Corners whose radii overlap along a side, which css-backgrounds-3
//! §corner-overlap scales together by the side over their sum, and
//! corners rounder than half a side, which keep their curves past its
//! middle: on a plain box, under a border, around an inset shadow and a
//! spread shadow, behind a gradient, in a layer clipped to the padding
//! box, and two opposite corners that meet in a lens.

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
    inline for (.{ .{ "overlap", "single", "bordered" }, .{ "lens", "inset", "layered" }, .{ "spread", "padded", "pill" } }) |names| {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        inline for (names) |name| ui.close(ui.open(.{ .classes = classes(&.{ "box", name }) }));
    }
}
