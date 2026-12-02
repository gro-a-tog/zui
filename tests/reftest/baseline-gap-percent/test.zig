//! Percentage gaps from a sheet read at run time, css-align-3 §8.1: a row
//! whose gap is a tenth of its content box's width, a column of a fixed
//! height whose gap is a tenth of its height, a row that wraps whose lines
//! are a fifth of its height apart, and a grid whose gutters are shares of
//! its width and its height.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A container of the class `name` holding `count` boxes of the classes
/// `box`.
fn boxes(ui: *zui.Ui, comptime name: []const u8, count: usize, comptime box: []const []const u8) void {
    const container = ui.open(.{ .classes = classes(&.{name}) });
    defer ui.close(container);
    for (0..count) |index| ui.close(ui.open(.{ .id = .index(index), .classes = classes(box) }));
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    boxes(ui, "row", 4, &.{"box"});
    boxes(ui, "column", 3, &.{"box"});
    boxes(ui, "lines", 3, &.{"box"});
    boxes(ui, "grid", 4, &.{ "box", "tall" });
}
