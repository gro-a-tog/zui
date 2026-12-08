//! The bullets of disc, circle and square drawn as shapes outside their
//! items, sized and placed from the ascent of the marker's font, at three
//! sizes and in a color, in a sheet read at run time.

const zui = @import("zui");

pub const known_difference = "every bullet stands where WebKit's does, its centre about 0.05 of a pixel from it, and a square takes the same ink; " ++
    "WebKit's rasterizer covers less of a curve's edge, 13% less ink on a ring and 6% less on a disc than the shape's area, so a few pixels at the edges of the rings differ (.audit/probes/css-lists/README.md)";

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

fn list(ui: *zui.Ui, comptime names: []const []const u8, comptime words: []const []const u8) void {
    const ul = ui.open(.{ .classes = classes(names) });
    defer ui.close(ul);
    inline for (words) |each| {
        const p = ui.openParagraph(.{ .classes = classes(&.{"li"}) }, .{});
        defer ui.closeParagraph(p);
        ui.write(each, .{});
    }
}

fn row(ui: *zui.Ui) zui.Ui.Node {
    return ui.open(.{ .classes = classes(&.{"row"}) });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const r = row(ui);
        defer ui.close(r);
        list(ui, &.{ "ul", "small" }, &.{ "small disc", "and again" });
        list(ui, &.{ "ul", "small", "circle" }, &.{"small circle"});
        list(ui, &.{ "ul", "small", "square" }, &.{"small square"});
    }
    const r = row(ui);
    defer ui.close(r);
    list(ui, &.{ "ul", "large", "blue" }, &.{"disc"});
    list(ui, &.{ "ul", "large", "circle" }, &.{"ring"});
    list(ui, &.{ "ul", "large", "square" }, &.{"box"});
}
