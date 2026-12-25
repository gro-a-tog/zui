//! Outlines over the children of their element and the blocks after it, under
//! what is positioned, and inside clips, opacities and transforms.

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
    inline for (.{ "plain", "inside", "nested", "placed", "level", "clips", "held", "faded", "moved", "row", "floats", "round" }) |name| {
        const cell = ui.open(.{ .classes = classes(&.{ "cell", name }) });
        defer ui.close(cell);
        {
            const one = ui.open(.{ .classes = classes(&.{"one"}) });
            defer ui.close(one);
            ui.close(ui.open(.{ .classes = classes(&.{"in"}) }));
        }
        ui.close(ui.open(.{ .classes = classes(&.{"two"}) }));
    }
}
