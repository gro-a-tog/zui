//! Corners whose radii overlap along a side, which css-backgrounds-3
//! §corner-overlap scales together, on plain boxes, borders, shadows,
//! gradients and clipped layers.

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
