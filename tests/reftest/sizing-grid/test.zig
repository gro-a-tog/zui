//! A grid item's containing block is its area, so a padding of 10% is of
//! the area's width on every side, not of the grid's (css-grid-2 §5.2, CSS
//! 2.2 §8.4), whether the item stretches or fits its content.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn item(ui: *zui.Ui, comptime name: []const u8) void {
    const element = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(element);
    ui.close(ui.open(.{ .classes = classes(&.{"box"}) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const grid = ui.open(.{ .classes = classes(&.{"grid"}) });
        defer ui.close(grid);
        item(ui, "cell");
        item(ui, "cell");
    }
    const grid = ui.open(.{ .classes = classes(&.{ "grid", "start" }) });
    defer ui.close(grid);
    item(ui, "left");
    item(ui, "left");
    item(ui, "cell");
    item(ui, "cell");
}
