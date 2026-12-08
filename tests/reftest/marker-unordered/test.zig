//! Bullets in disc, circle and square, a marker of a string, and a
//! `::marker` that takes its own color, size and content, in a sheet read
//! at run time.

const zui = @import("zui");

pub const known_difference = "WebKit paints disc, circle and square as shapes of its own size and place, where zui writes the symbols U+2022, U+25E6 and U+25AA " ++
    "that css-counter-styles-3 gives those styles; the marker of a string, the content of a ::marker and their colors match (.audit/probes/list-counters/README.md)";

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
