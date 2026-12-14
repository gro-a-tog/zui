//! Three sliders under zui's own look, which the page's sheet does not
//! name: empty, half full and full. The reference draws each as four
//! plain elements with the classes of the parts, under a copy of the look
//! in a layer.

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
    _ = ui.slider(.named("empty"), .{ .value = 0 });
    _ = ui.slider(.named("half"), .{ .value = 0.5 });
    _ = ui.slider(.named("full"), .{ .value = 1 });
}
