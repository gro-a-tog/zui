//! Declarations written straight inside a `@media`, a `@supports` and a
//! `@container` nested in a style rule, with the declarations after a
//! nested rule among them.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn card(ui: *zui.Ui, dots: usize) void {
    const node = ui.open(.{ .classes = classes(&.{"card"}) });
    defer ui.close(node);
    for (0..dots) |_| ui.close(ui.open(.{ .classes = classes(&.{"dot"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    card(ui, 2);
    card(ui, 1);
    const shelf = ui.open(.{ .classes = classes(&.{"shelf"}) });
    defer ui.close(shelf);
    ui.close(ui.open(.{ .classes = classes(&.{"bar"}) }));
}
