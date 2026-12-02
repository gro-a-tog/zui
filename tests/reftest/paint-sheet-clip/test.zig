//! Each shape of `clip-path` from a sheet read at run time: an inset with
//! rounded corners, a circle, an ellipse off center, and a polygon, each
//! cutting three children, the middle one wider than the box, as
//! `paint-clip-shapes` declares them in Zig.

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
    inline for (.{ "inset", "circle", "ellipse", "triangle" }) |name| {
        const c = ui.open(.{ .classes = classes(&.{ "c", name }) });
        defer ui.close(c);
        ui.close(ui.open(.{ .classes = classes(&.{"f"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"k"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"f"}) }));
    }
}
