//! Three upright sliders under zui's own look: empty, half full and full,
//! each filled from its foot.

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
    const upright = classes(&.{"upright"});
    _ = ui.slider(.named("empty"), .{ .value = 0, .orientation = .vertical, .classes = upright });
    _ = ui.slider(.named("half"), .{ .value = 0.5, .orientation = .vertical, .classes = upright });
    _ = ui.slider(.named("full"), .{ .value = 1, .orientation = .vertical, .classes = upright });
}
