//! Sizes that compare a length with a percentage, as `min(100%, 250px)`
//! does, and sizes that fill what holds them: of a block, a flex item, a
//! grid item and an absolute box, and as a limit and a flex basis.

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
    inline for (.{ "least", "most", "held", "rounded", "limits", "fills" }) |name| {
        ui.close(ui.open(.{ .classes = classes(&.{ "bar", name }) }));
    }
    inline for (.{ .{ "row", "item", "basis" }, .{ "grid", "cell", "wide" } }) |names| {
        const around = ui.open(.{ .classes = classes(&.{names[0]}) });
        defer ui.close(around);
        ui.close(ui.open(.{ .classes = classes(&.{names[1]}) }));
        ui.close(ui.open(.{ .classes = classes(&.{names[2]}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"placed"}) }));
}
