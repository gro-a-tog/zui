//! `-webkit-text-fill-color` colors the glyphs of a text and the lines and the
//! marker beside it, in place of `color`, which a border and a box still take
//! (compat §3.6).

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
    paragraph(ui, &.{ "boxed", "filled" }, "Filled in green");
    {
        const p = ui.openParagraph(.{ .classes = classes(&.{ "under", "filled" }) }, .{});
        defer ui.closeParagraph(p);
        ui.write("Under ", .{});
        {
            const span = ui.open(.{ .display = .@"inline", .classes = classes(&.{"current"}) });
            defer ui.close(span);
            ui.write("a line", .{});
        }
        ui.write(" of green", .{});
    }
    paragraph(ui, &.{ "li", "filled" }, "An item");
    paragraph(ui, &.{ "narrow", "first", "filled" }, "The first line has no color of its own");
    paragraph(ui, &.{"gradient"}, "Gradient");
}

fn paragraph(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}
