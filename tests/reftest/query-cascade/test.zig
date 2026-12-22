//! Media queries and layers nested in each other keep the cascade's order,
//! an important declaration behind a query wins, and a rule nested inside
//! a query applies through its parent.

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
    ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
    ui.close(ui.open(.{ .classes = classes(&.{ "box", "wide" }) }));
    const card = ui.open(.{ .classes = classes(&.{"card"}) });
    defer ui.close(card);
    ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
}
