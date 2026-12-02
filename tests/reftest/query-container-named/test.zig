//! A named query container around an unnamed one: a query by name finds
//! the outer one, a query with no name the nearest, and a name no
//! container has finds none.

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
    const outer = ui.open(.{ .classes = classes(&.{"outer"}) });
    defer ui.close(outer);
    const inner = ui.open(.{ .classes = classes(&.{"inner"}) });
    defer ui.close(inner);
    ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
}
