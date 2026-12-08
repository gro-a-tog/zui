//! A hidden element hands its visibility down: a child that asks for
//! `visible` shows, in its place inside the hidden parent's padding, and
//! one that asks for nothing stays hidden (CSS 2.2 §11.2).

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
    ui.close(ui.open(.{ .classes = classes(&.{"marker"}) }));
    {
        const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
        defer ui.close(outer);
        ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"shown"}) }));
        ui.close(ui.open(.{ .classes = classes(&.{"plain"}) }));
    }
    ui.close(ui.open(.{ .classes = classes(&.{"marker"}) }));
}
