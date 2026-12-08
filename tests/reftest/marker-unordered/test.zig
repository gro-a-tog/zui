//! Bullets in disc, circle and square drawn as shapes, a marker of a
//! string, and a `::marker` that takes its own color, size and content, in
//! a sheet read at run time.

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn item(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn list(ui: *zui.Ui, comptime names: []const []const u8, comptime words: []const []const u8) void {
    const ul = ui.open(.{ .classes = classes(names) });
    defer ui.close(ul);
    inline for (words) |each| item(ui, &.{"li"}, each);
}

pub fn declare(ui: *zui.Ui) void {
    {
        const page = ui.open(.{ .classes = classes(&.{"page"}) });
        defer ui.close(page);
        list(ui, &.{"ul"}, &.{ "disc", "disc again" });
        list(ui, &.{ "ul", "circle" }, &.{ "circle", "circle again" });
        list(ui, &.{ "ul", "square" }, &.{ "square", "square again" });
    }
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    list(ui, &.{ "ul", "styled" }, &.{ "a big red marker", "and the line it grows" });
    const ul = ui.open(.{ .classes = classes(&.{ "ul", "dashed" }) });
    defer ui.close(ul);
    item(ui, &.{"li"}, "a string");
    item(ui, &.{ "li", "said" }, "its own content");
}
