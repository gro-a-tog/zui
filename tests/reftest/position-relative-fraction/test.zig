//! The text of a relative box starts where its insets put it, between two
//! device pixels too: a text alone, a paragraph, one in an inline block, and
//! one that two boxes move (CSS 2.2 §9.4.3).

const zui = @import("zui");

const words = "illuminating minimum";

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
    inline for (.{ &.{"row"}, &.{ "row", "quarter" }, &.{ "row", "half" } }) |names| {
        const row = ui.open(.{ .classes = classes(names) });
        defer ui.close(row);
        ui.write(words, .{});
    }
    inline for (.{ "quarter", "back" }) |name| paragraph(ui, &.{ "row", name });
    {
        const row = ui.openParagraph(.{ .classes = classes(&.{"row"}) }, .{});
        defer ui.closeParagraph(row);
        paragraph(ui, &.{"inner"});
    }
    const outer = ui.open(.{ .classes = classes(&.{"third"}) });
    defer ui.close(outer);
    paragraph(ui, &.{ "row", "third" });
}

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}
