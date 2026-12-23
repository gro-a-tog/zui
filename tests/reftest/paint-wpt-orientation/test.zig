//! A picture whose file says how it was turned (css-images-3 §6.2), as a
//! background at its own size, contained, tiled and stretched.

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
    inline for (.{ "upright", "contained", "tiled", "sized" }) |name| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", name }) });
        defer ui.close(tile);
        ui.close(ui.open(.{ .classes = classes(&.{"inside"}) }));
    }
}
