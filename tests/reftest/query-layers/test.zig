//! A layer first named inside a `@media` rule takes its place in the layer
//! order only while the condition holds.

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
    ui.close(ui.open(.{ .classes = classes(&.{"swatch"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "swatch", "wide" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "swatch", "tall" }) }));
}
