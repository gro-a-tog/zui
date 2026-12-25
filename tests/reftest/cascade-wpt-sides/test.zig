//! Margins, paddings and insets that compare a length with a percentage, as
//! css-values-4 §10.9 resolves them in layout.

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
    holding(ui, "gutter", &.{"in"});
    holding(ui, "pushed", &.{});
    holding(ui, "after", &.{"in"});
    holding(ui, "pulled", &.{});
    holding(ui, "row", &.{ "item", "item" });
    holding(ui, "grid", &.{ "cell", "cell" });
    holding(ui, "corner", &.{});
    holding(ui, "filling", &.{"moved"});
    holding(ui, "zoomed", &.{"in"});
}

/// An element of the class `name` that holds an empty one of each class of
/// `inner`.
fn holding(ui: *zui.Ui, comptime name: []const u8, comptime inner: []const []const u8) void {
    const box = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(box);
    inline for (inner) |class| ui.close(ui.open(.{ .classes = classes(&.{class}) }));
}
