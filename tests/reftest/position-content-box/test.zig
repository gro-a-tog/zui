//! Boxes out of flow whose sizes are percentages of their containing block and
//! leave out their padding and borders, from a sheet read at run time.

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
    inline for (.{ "corner", "far", "fixed", "sum", "most", "least", "between", "level" }) |name| {
        const box = ui.open(.{ .classes = classes(&.{ "box", name }) });
        defer ui.close(box);
        ui.close(ui.open(.{ .classes = classes(&.{"in"}) }));
    }
}
