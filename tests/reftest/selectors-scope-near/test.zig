//! A custom property that two scopes set, where the nearer scoping root
//! wins, and a declaration straight inside `@scope`.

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

/// A scope of class `outer` that holds one of class `inner` with a box in
/// it, and then a box of its own.
fn nest(ui: *zui.Ui, comptime outer: []const u8, comptime inner: []const u8) void {
    const around = ui.open(.{ .classes = classes(&.{outer}) });
    defer ui.close(around);
    {
        const within = ui.open(.{ .classes = classes(&.{inner}) });
        defer ui.close(within);
        box(ui);
    }
    box(ui);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    nest(ui, "light", "dark");
    nest(ui, "dark", "light");
    box(ui);
}
