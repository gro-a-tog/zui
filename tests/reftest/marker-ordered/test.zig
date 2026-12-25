//! Ordered lists in decimal, lower Roman and upper alphabetic, one that
//! starts at 3, one reversed, an item whose value is 10, and markers outside
//! and inside, in a sheet read at run time.

const zui = @import("zui");

pub const files: []const zui.text.File = &.{.{ .name = "Inter-Whole-Subset.ttf", .bytes = @embedFile("Inter-Whole-Subset.ttf") }};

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
    const ol = ui.open(.{ .classes = classes(names) });
    defer ui.close(ol);
    inline for (words) |each| item(ui, &.{"li"}, each);
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const row = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(row);
        list(ui, &.{"ol"}, &.{ "apples", "pears", "plums" });
        list(ui, &.{ "ol", "roman" }, &.{ "third", "fourth", "fifth" });
        list(ui, &.{ "ol", "alpha" }, &.{ "last", "middle", "first" });
    }
    const row = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(row);
    {
        const ol = ui.open(.{ .classes = classes(&.{ "ol", "wide" }) });
        defer ui.close(ol);
        item(ui, &.{"li"}, "an item that wraps onto a second line");
        item(ui, &.{ "li", "value" }, "ten");
        item(ui, &.{"li"}, "eleven");
    }
    list(ui, &.{ "ol", "inside" }, &.{ "an inside marker wraps with its text", "short" });
}
