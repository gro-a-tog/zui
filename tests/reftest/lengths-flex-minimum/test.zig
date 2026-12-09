//! A flex item's automatic minimum, from a sheet read at run time: items
//! that would shrink below the box they hold stop at it, unless they
//! declare a minimum of 0, scroll, or declare a smaller width, along a row
//! and down a column (css-flexbox-1 §4.5). Across a row, an item that
//! stretches and declares a minimum of 0 takes the line's height below its
//! content, as CSS's automatic minimum of 0 across the direction has it.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn item(ui: *zui.Ui, comptime names: []const []const u8, comptime inside: []const u8) void {
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    ui.close(ui.open(.{ .classes = classes(&.{inside}) }));
}

fn row(ui: *zui.Ui, comptime first: []const []const u8, comptime second: []const []const u8) void {
    const parent = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(parent);
    item(ui, first, "wide");
    item(ui, second, "wide");
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    row(ui, &.{"item"}, &.{"item"});
    row(ui, &.{ "item", "zero" }, &.{ "item", "zero" });
    row(ui, &.{ "item", "scroll" }, &.{ "item", "scroll" });
    row(ui, &.{ "item", "sized" }, &.{"item"});
    {
        const cross = ui.open(.{ .classes = classes(&.{"cross"}) });
        defer ui.close(cross);
        item(ui, &.{"free"}, "high");
    }
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    item(ui, &.{"down"}, "tall");
    item(ui, &.{"down"}, "tall");
}
