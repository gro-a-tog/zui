//! The pointer rests on a button under a sheet of glass whose
//! `pointer-events` is `none`: the button takes its hover look, and the glass
//! none.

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
    for ([_][]const u8{ "Save", "Open", "Close" }) |label| {
        const button = ui.open(.{ .classes = classes(&.{"button"}) });
        defer ui.close(button);
        ui.write(label, .{});
    }
    ui.close(ui.open(.{ .classes = classes(&.{"glass"}) }));
}
