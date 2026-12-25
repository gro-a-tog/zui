//! `content`, the counter properties and `list-style` take the custom properties
//! of each element. An empty string makes a box with no line (css-variables-1
//! §3).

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
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    inline for (.{
        .{ "dashes", &.{ .{ &.{"li"}, "Seven" }, .{ &.{ "li", "red" }, "Eight" } } },
        .{ "roman", &.{ .{ &.{"li"}, "Four" }, .{ &.{"li"}, "Five" } } },
    }) |list| {
        const box = ui.open(.{ .classes = classes(&.{ "list", list[0] }) });
        defer ui.close(box);
        inline for (list[1]) |item| paragraph(ui, item[0], item[1]);
    }
    paragraph(ui, &.{ "note", "long" }, "of a note");
    paragraph(ui, &.{ "note", "short" }, "of a note");
}

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}
