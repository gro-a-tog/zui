//! Origins of a transform in pixels, in ems, as the sum of a share of the box
//! and a length, and from the right edge.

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
    inline for (.{ "pixels", "ems", "sum", "far" }) |name| {
        const frame = ui.open(.{ .classes = classes(&.{"frame"}) });
        defer ui.close(frame);
        ui.close(ui.open(.{ .classes = classes(&.{ "tile", name }) }));
    }
}
