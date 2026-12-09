//! The bullets of disc, circle and square drawn as shapes inside their
//! items, at the start of the first line, in a sheet read at run time.

const zui = @import("zui");

pub const known_difference = "each bullet stands where WebKit's does and takes the ascent of its font as its width, as WebKit gives a bullet inside its item, so the text after it starts where WebKit's does; " ++
    "WebKit's rasterizer covers less of a curve's edge, so a few pixels at the edges of the rings differ, as on lists-bullets (.audit/probes/css-lists/README.md)";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn list(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const ul = ui.open(.{ .classes = classes(names) });
    defer ui.close(ul);
    const p = ui.openParagraph(.{ .classes = classes(&.{"li"}) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const r = ui.open(.{ .classes = classes(&.{"row"}) });
        defer ui.close(r);
        list(ui, &.{ "ul", "inside" }, "inside disc");
        list(ui, &.{ "ul", "inside", "circle" }, "inside circle");
        list(ui, &.{ "ul", "inside", "square" }, "inside square");
    }
    const r = ui.open(.{ .classes = classes(&.{"row"}) });
    defer ui.close(r);
    list(ui, &.{ "ul", "inside", "large" }, "disc");
    list(ui, &.{ "ul", "inside", "large", "circle" }, "ring");
}
