//! Rules inside `@scope` with a limit, and two scopes that reach one
//! element, where the nearer scoping root wins.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn box(ui: *zui.Ui) void {
    ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const card = ui.open(.{ .classes = classes(&.{"card"}) });
        defer ui.close(card);
        box(ui);
        const content = ui.open(.{ .classes = classes(&.{"content"}) });
        defer ui.close(content);
        box(ui);
    }
    box(ui);
    {
        const light = ui.open(.{ .classes = classes(&.{"light"}) });
        defer ui.close(light);
        {
            const dark = ui.open(.{ .classes = classes(&.{"dark"}) });
            defer ui.close(dark);
            box(ui);
        }
        box(ui);
    }
}
