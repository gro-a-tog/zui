//! Style queries of custom properties: a card asks the panel around it,
//! which declares the property itself or inherits it from the page, and
//! the page declares one only past a width.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn panel(ui: *zui.Ui, comptime names: []const []const u8, cards: usize) void {
    const node = ui.open(.{ .classes = classes(names) });
    defer ui.close(node);
    for (0..cards) |_| ui.close(ui.open(.{ .classes = classes(&.{"card"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    panel(ui, &.{"panel"}, 2);
    panel(ui, &.{ "panel", "dark" }, 1);
    panel(ui, &.{ "panel", "compact", "light" }, 2);
}
