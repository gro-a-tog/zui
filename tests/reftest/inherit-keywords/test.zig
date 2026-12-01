//! `inherit` and `unset` of `color` and `font-size` in a sheet read at run
//! time take the parent's values, `initial` takes the values CSS starts
//! them at, black and sixteen pixels, and an important `inherit` wins over
//! the color an element sets itself with `styleText`, which stands for the
//! page's inline style.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

const green: zui.geometry.Color = .rgb(0x15803d);

fn line(ui: *zui.Ui, comptime names: []const []const u8, own: ?zui.geometry.Color, words: []const u8) void {
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    if (own) |color| ui.styleText(.{ .color = color });
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    ui.write("Red at eighteen from the page", .{});
    line(ui, &.{"blue"}, null, "Blue at twelve");
    line(ui, &.{ "blue", "inherit" }, null, "Red at eighteen by inherit");
    line(ui, &.{ "blue", "unset" }, null, "Red at eighteen by unset");
    line(ui, &.{ "blue", "initial" }, null, "Black at sixteen by initial");
    line(ui, &.{"forced"}, green, "Red over its own green");
    line(ui, &.{}, green, "Its own green");
}
