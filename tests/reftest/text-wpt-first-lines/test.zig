//! The first line of a paragraph alone takes the looks of its first line, empty
//! or not. White space collapses before the case of the first letter changes
//! (css-pseudo-4 §2.1, css-text-3 §2.1).

const zui = @import("zui");

fn classes(comptime names: []const []const u8) []const zui.Tape.Class {
    return comptime list: {
        var atoms: [names.len]zui.Tape.Class = undefined;
        for (names, &atoms) |name, *atom| atom.* = .fromName(name);
        const final = atoms;
        break :list &final;
    };
}

/// A paragraph of the class `line` and of `names`, which holds `words`.
fn line(ui: *zui.Ui, comptime names: []const []const u8, words: []const u8) void {
    const p = ui.openParagraph(.{ .classes = classes(&[_][]const u8{"line"} ++ names) }, .{});
    defer ui.closeParagraph(p);
    ui.write(words, .{});
}

fn span(ui: *zui.Ui, words: []const u8) void {
    const inside = ui.open(.{ .display = .@"inline" });
    defer ui.close(inside);
    ui.write(words, .{});
}

pub fn declare(ui: *zui.Ui) void {
    const column = ui.open(.{ .classes = classes(&.{"column"}) });
    defer ui.close(column);
    line(ui, &.{ "lines", "tall" }, "\nsecond");
    line(ui, &.{ "lines", "tall" }, "first\nsecond");
    line(ui, &.{ "spaces", "capital" }, "\n  the   first   letter");
    const p = ui.openParagraph(.{ .classes = classes(&.{ "line", "spaces", "capital" }) }, .{});
    defer ui.closeParagraph(p);
    ui.write("  ", .{});
    span(ui, "  the  ");
    ui.write("  first\n letter   of   ", .{});
    span(ui, "  a   run  ");
    ui.write("  ", .{});
}
