//! `text-align` for texts that stand in no paragraph.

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
    loose(ui, &.{ "cell", "box", "center" }, "a short row\nand a row that is longer");
    loose(ui, &.{ "cell", "box", "end", "line" }, "One underlined text that wraps in its box and ends at its right edge.");
    loose(ui, &.{ "cell", "box", "rtl", "end" }, "start of it\nand the rest of it");
    loose(ui, &.{ "cell", "box", "rtl", "center" }, "start of it\nand the rest of it");
    loose(ui, &.{ "cell", "box", "narrow", "center" }, "a\nunbreakablelongword\nword");
    loose(ui, &.{ "cell", "column", "center" }, "an item of a column\nin two rows");
    loose(ui, &.{ "cell", "row", "center" }, "one item\nas wide as its longest row");
    const around = ui.open(.{ .classes = classes(&.{ "cell", "box", "center" }) });
    defer ui.close(around);
    ui.close(ui.open(.{ .classes = classes(&.{"float"}) }));
    ui.write("beside a float\nand then under it, in the whole box", .{});
}

fn loose(ui: *zui.Ui, comptime names: []const []const u8, comptime text: []const u8) void {
    const box = ui.open(.{ .classes = classes(names) });
    defer ui.close(box);
    ui.write(text, .{});
}
