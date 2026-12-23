//! The outside marker of a list item stands before its border box, so that
//! padding, an indent and an alignment move the text alone, and an item that
//! reads right to left has it on its right, with a closed triangle that points
//! left (css-lists-3 §3.4).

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

pub fn declare(ui: *zui.Ui) void {
    const page = ui.open(.{ .classes = classes(&.{"page"}) });
    defer ui.close(page);
    inline for (.{ &.{"ul"}, &.{ "ul", "rtl" } }) |names| {
        const ul = ui.open(.{ .classes = classes(names) });
        defer ui.close(ul);
        item(ui, &.{"li"}, "plain");
        item(ui, &.{ "li", "pad" }, "padding");
        item(ui, &.{ "li", "pad", "edge", "square" }, "border");
        item(ui, &.{ "li", "indent", "square" }, "indent");
        item(ui, &.{ "li", "center" }, "center");
        item(ui, &.{ "li", "pad", "open" }, "open");
        item(ui, &.{ "li", "pad", "closed" }, "closed");
        item(ui, &.{ "li", "pad", "inside" }, "inside");
        if (names.len == 1) item(ui, &.{ "li", "pad", "number" }, "number");
    }
}
