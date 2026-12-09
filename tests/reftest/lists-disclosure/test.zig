//! The triangles of disclosure-closed and disclosure-open, filled where a
//! bullet would stand, outside and inside their items, at two sizes and in
//! a color, in a sheet read at run time.

const zui = @import("zui");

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

fn row(ui: *zui.Ui) zui.Ui.Node {
    return ui.open(.{ .classes = classes(&.{"row"}) });
}

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    {
        const r = row(ui);
        defer ui.close(r);
        list(ui, &.{ "ul", "closed" }, "closed");
        list(ui, &.{ "ul", "open" }, "open");
        list(ui, &.{ "ul", "closed", "inside" }, "inside");
    }
    const r = row(ui);
    defer ui.close(r);
    list(ui, &.{ "ul", "large", "closed", "blue" }, "shut");
    list(ui, &.{ "ul", "large", "open" }, "open");
    list(ui, &.{ "ul", "large", "open", "inside" }, "in");
}
