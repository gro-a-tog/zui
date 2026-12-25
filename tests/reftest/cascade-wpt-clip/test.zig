//! `clip` from a sheet read at run time (css-masking-1 §clip-property): it
//! cuts an absolutely positioned element and what it holds to a rectangle.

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
    inline for (.{ "all", "auto", "spaces", "outside", "relative", "empty", "percent", "round" }) |name| {
        const tile = ui.open(.{ .classes = classes(&.{ "tile", name }) });
        defer ui.close(tile);
        ui.close(ui.open(.{ .classes = classes(&.{"in"}) }));
    }
    const level = ui.open(.{ .classes = classes(&.{ "tile", "level" }) });
    ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
    ui.close(level);
    ui.close(ui.open(.{ .classes = classes(&.{"over"}) }));
}
