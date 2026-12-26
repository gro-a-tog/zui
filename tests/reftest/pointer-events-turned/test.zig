//! The pointer rests on a turned panel of `pointer-events: none`, past the
//! button of `auto` inside it: the box under the panel takes its hover look.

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
    ui.close(ui.open(.{ .classes = classes(&.{"under"}) }));
    const panel = ui.open(.{ .classes = classes(&.{"panel"}) });
    defer ui.close(panel);
    ui.close(ui.open(.{ .classes = classes(&.{"button"}) }));
}
