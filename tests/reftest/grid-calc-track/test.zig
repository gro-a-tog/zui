//! A grid track's `calc()` of a length and a percentage in fixed tracks,
//! `minmax()`, `fit-content()` and rows, resolved against the content box
//! (css-grid-2 §7.2.1).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn leaf(ui: *zui.Ui, comptime name: []const u8) void {
    ui.close(ui.open(.{ .classes = classes(&.{name}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const fixed = ui.open(.{ .classes = classes(&.{"fixed"}) });
        defer ui.close(fixed);
        leaf(ui, "a");
        leaf(ui, "b");
        leaf(ui, "c");
    }
    {
        const limits = ui.open(.{ .classes = classes(&.{"limits"}) });
        defer ui.close(limits);
        leaf(ui, "a");
        const wide = ui.open(.{ .classes = classes(&.{"wide"}) });
        leaf(ui, "bar");
        leaf(ui, "bar");
        ui.close(wide);
        leaf(ui, "c");
    }
    const rows = ui.open(.{ .classes = classes(&.{"rows"}) });
    defer ui.close(rows);
    leaf(ui, "a");
    leaf(ui, "b");
    leaf(ui, "c");
    leaf(ui, "a");
}
