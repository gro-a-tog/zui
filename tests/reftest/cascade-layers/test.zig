//! Cascade layers of a sheet read at run time: their order for normal and
//! important declarations, rules in no layer, sublayers, and a `@layer`
//! statement that fixes the order.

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
    ui.close(ui.open(.{ .classes = classes(&.{"tile"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "u" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "imp" }) }));
    ui.close(ui.open(.{ .id = .named("t4"), .classes = classes(&.{ "tile", "x" }) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "tile", "nested" }) }));
}
